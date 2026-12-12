import Foundation

public enum AntigravityProviderDescriptor {
    public static let descriptor: ProviderDescriptor = Self.makeDescriptor()
    static func makeDescriptor() -> ProviderDescriptor {
        ProviderDescriptor(
            id: .antigravity,
            menuBarMetrics: ProviderMenuBarMetricCapabilities(
                supported: [.automatic, .primary, .secondary],
                namedExtras: [
                    "antigravity-quota-summary-gemini-5h": "Gemini 5-hour",
                    "antigravity-quota-summary-gemini-weekly": "Gemini weekly",
                    "antigravity-quota-summary-3p-5h": "Claude/GPT 5-hour",
                    "antigravity-quota-summary-3p-weekly": "Claude/GPT weekly",
                ],
                namedExtraShortLabels: [
                    "antigravity-quota-summary-gemini-5h": "5h",
                    "antigravity-quota-summary-gemini-weekly": "G W",
                    "antigravity-quota-summary-3p-weekly": "C/G W",
                ],
                pickerLabels: [.primary: "Session", .secondary: "Weekly"]),
            metadata: ProviderMetadata(
                id: .antigravity,
                displayName: "Antigravity",
                shortDisplayName: "Anti",
                sessionLabel: "Gemini Models",
                weeklyLabel: "Claude and GPT",
                opusLabel: nil,
                supportsOpus: false,
                supportsCredits: false,
                creditsHint: "",
                toggleTitle: "Show Antigravity usage (experimental)",
                cliName: "antigravity",
                defaultEnabled: false,
                isPrimaryProvider: false,
                usesAccountFallback: false,
                sharePlanLabels: [
                    "free": "Free", "paid": "Paid", "pro": "Pro",
                    "ultra": "Google AI Ultra", "google ai ultra": "Google AI Ultra",
                ],
                debugLogUnavailableMessage: "Antigravity debug log not yet implemented",
                debugPane: ProviderDebugPaneCapabilities(errorSimulationOrder: 3),
                dashboardURL: nil,
                statusPageURL: nil,
                statusLinkURL: "https://www.google.com/appsstatus/dashboard/products/npdyhgECDJ6tB66MxXyo/history",
                statusWorkspaceProductID: "npdyhgECDJ6tB66MxXyo"),
            branding: ProviderBranding(
                iconStyle: .init(provider: .antigravity),
                iconResourceName: "ProviderIcon-antigravity",
                color: ProviderColor(red: 96 / 255, green: 186 / 255, blue: 126 / 255),
                confettiPalette: [
                    ProviderColor(hex: 0x4285F4),
                    ProviderColor(hex: 0x34A853),
                    ProviderColor(hex: 0xFBBC04),
                ]),
            tokenCost: ProviderTokenCostConfig(
                supportsTokenCost: true,
                noDataMessage: { Self.noDataMessageKey },
                menuHintLines: [.localized(self.estimateHintKey)],
                supportsTokenSnapshot: true,
                settingsStatusOrder: 3,
                showsHintInProviderDetails: true,
                estimateDisclaimer: "Local usage × public API prices · not Antigravity charges or credits",
                historyTitleStyle: .compact,
                hintPlacement: .beforeRequestHistory,
                chartEstimateDisclaimer: .localized(self.estimateHintKey),
                presentation: .costAndTokens),
            pace: ProviderPaceCapability(sessionPaceWindowRule: .windowDuration(minutes: 300)),
            history: .alwaysTracked,
            presentation: ProviderUsagePresentation(
                iconWindowResolver: self.iconWindows,
                // Provider-specific by design: Antigravity decorates its mixed-model usage with the Gemini badge.
                iconDecorations: [.gemini, .antigravity],
                semanticWindowResolver: self.semanticWindows,
                requestedMenuBarLaneOrders: [
                    .primary: [.primary, .secondary, .tertiary],
                    .secondary: [.secondary, .primary, .tertiary],
                    .tertiary: [.tertiary, .secondary, .primary],
                ],
                automaticSelectionPrioritizesExhaustedWindow: false,
                menuBarWindowResolver: self.menuBarWindow,
                widgetRowLimitResolver: { rows, family in
                    guard rows?.contains(where: { $0.id.hasPrefix(Self.quotaSummaryPrefix) }) == true else {
                        return nil
                    }
                    return family == .small ? 2 : 3
                },
                menuCard: ProviderMenuCardPresentation(
                    supportsInlineTokenCostDashboard: true,
                    showsQuotaWeekCost: true,
                    // Antigravity has no single account-wide weekly quota: it reports a weekly bucket
                    // per model family, and `semanticWindows` surfaces whichever family is most
                    // constrained, while the cost bucketed into it spans every model.
                    quotaWindowNote: self.quotaWindowNoteKey,
                    // Because that surfaced reset belongs to whichever family currently leads, stored
                    // observations name unrelated families' resets and must not become boundaries.
                    ignoresObservedQuotaResetBoundaries: true)),
            fetchPlan: ProviderFetchPlan(
                sourceModes: [.auto, .cli, .statusline],
                pipeline: ProviderFetchPipeline(
                    resolveStrategies: self.resolveStrategies,
                    resolveFallbackError: self.resolveFallbackError)),
            cli: ProviderCLIConfig(
                name: "antigravity",
                versionDetector: nil,
                supportsCostCommand: true),
            nativeAppBundleIdentifiers: ["com.google.antigravity"],
            configNormalizer: { config in
                config.tokenAccounts = nil
                if let source = config.source, source != .statusline {
                    config.source = .auto
                }
            })
    }

    static let estimateHintKey = "antigravity_cost_estimate_hint"
    static let quotaWindowNoteKey = "antigravity_quota_window_note"
    static let noDataMessageKey = "antigravity_no_priced_token_history"

    private static let quotaSummaryPrefix = "antigravity-quota-summary-"
    private static let compactFallbackPrefix = "antigravity-compact-fallback-"

    private static func semanticWindows(snapshot: UsageSnapshot) -> ProviderSemanticWindows {
        let rows = (snapshot.extraRateWindows ?? []).filter { $0.id.hasPrefix(self.quotaSummaryPrefix) }
        guard !rows.isEmpty else {
            return ProviderUsagePresentation.standardSemanticWindows(snapshot: snapshot)
        }
        // Family representatives can use different cadences; unavailable summary lanes must stay unavailable.
        let known = rows.filter(\.usageKnown)
        return ProviderSemanticWindows(
            session: self.mostConstrained(windows: known, minutes: 300),
            weekly: self.mostConstrained(windows: known, minutes: 7 * 24 * 60))
    }

    private static func iconWindows(context: ProviderIconWindowContext) -> ProviderUsageWindowPair {
        let windows = (context.snapshot.extraRateWindows ?? [])
            .filter { $0.usageKnown && $0.id.hasPrefix(self.quotaSummaryPrefix) }
        guard !windows.isEmpty else { return ProviderUsageWindowPair(primary: nil, secondary: nil) }
        return ProviderUsageWindowPair(
            primary: self.mostConstrained(windows: windows, minutes: 300),
            secondary: self.mostConstrained(windows: windows, minutes: 7 * 24 * 60))
    }

    private static func mostConstrained(windows: [NamedRateWindow], minutes: Int) -> RateWindow? {
        windows
            .filter { $0.window.windowMinutes == minutes }
            .max { lhs, rhs in
                if lhs.window.usedPercent != rhs.window.usedPercent {
                    return lhs.window.usedPercent < rhs.window.usedPercent
                }
                // Provider-specific by design: Gemini is Antigravity's own quota family and wins usage ties.
                let lhsGemini = AntigravityQuotaFamilyVisibility
                    .knownFamily(windowID: lhs.id, title: lhs.title) == .gemini
                let rhsGemini = AntigravityQuotaFamilyVisibility
                    .knownFamily(windowID: rhs.id, title: rhs.title) == .gemini
                if lhsGemini != rhsGemini {
                    return rhsGemini
                }
                return lhs.id > rhs.id
            }?
            .window
    }

    private static func menuBarWindow(
        context: ProviderMenuBarWindowContext) -> ProviderMenuBarWindowResolution
    {
        switch context.metric {
        case .primary, .secondary, .tertiary:
            let order = self.descriptor.presentation.requestedMenuBarLaneOrder(for: context.metric)
            return .resolved(
                ProviderUsagePresentation.window(in: context.snapshot, following: order)
                    ?? self.mostConstrainedExtraWindow(
                        snapshot: context.snapshot,
                        prefix: self.compactFallbackPrefix))
        case .average where !context.supportsAverage:
            return .resolved(ProviderUsagePresentation.window(
                in: context.snapshot,
                following: [.primary, .secondary, .tertiary]))
        case .automatic:
            if context.prioritizesExhaustedQuotas,
               let ranked = self.rankedQuotaSummaryWindow(snapshot: context.snapshot, now: context.now)
            {
                return .resolved(ranked)
            }
            return .resolved(
                self.mostConstrainedExtraWindow(snapshot: context.snapshot, prefix: self.quotaSummaryPrefix)
                    ?? ProviderUsagePresentation.mostConstrained(
                        context.snapshot.primary,
                        context.snapshot.secondary,
                        context.snapshot.tertiary)
                    ?? self.mostConstrainedExtraWindow(
                        snapshot: context.snapshot,
                        prefix: self.compactFallbackPrefix))
        default:
            return .unhandled
        }
    }

    private static func mostConstrainedExtraWindow(snapshot: UsageSnapshot, prefix: String) -> RateWindow? {
        let windows = (snapshot.extraRateWindows ?? [])
            .filter { $0.usageKnown && $0.id.hasPrefix(prefix) }
            .map(\.window)
        let usable = windows.filter { $0.usedPercent < 100 }
        return (usable.isEmpty ? windows : usable).max(by: { $0.usedPercent < $1.usedPercent })
    }

    private static func rankedQuotaSummaryWindow(snapshot: UsageSnapshot, now: Date) -> RateWindow? {
        (snapshot.extraRateWindows ?? [])
            .filter {
                $0.usageKnown &&
                    $0.id.hasPrefix(self.quotaSummaryPrefix) &&
                    $0.window.usedPercent.isFinite &&
                    [300, 7 * 24 * 60].contains($0.window.windowMinutes)
            }
            .max { lhs, rhs in
                if lhs.window.usedPercent != rhs.window.usedPercent {
                    return lhs.window.usedPercent < rhs.window.usedPercent
                }
                let lhsReset = lhs.window.resetsAt.flatMap { $0 > now ? $0 : nil }
                let rhsReset = rhs.window.resetsAt.flatMap { $0 > now ? $0 : nil }
                if (lhsReset == nil) != (rhsReset == nil) {
                    return lhsReset == nil
                }
                if let lhsReset, let rhsReset, lhsReset != rhsReset {
                    return lhsReset > rhsReset
                }
                return lhs.id < rhs.id
            }?
            .window
    }

    private static func resolveStrategies(context: ProviderFetchContext) async -> [any ProviderFetchStrategy] {
        switch context.sourceMode {
        case .auto:
            [
                AntigravityCLIUsageFetchStrategy(),
                AntigravityStatusLineFetchStrategy(),
                AntigravityOfflineFetchStrategy(),
            ]
        case .cli:
            [AntigravityCLIUsageFetchStrategy()]
        case .statusline:
            [AntigravityStatusLineFetchStrategy()]
        case .oauth, .web, .api:
            []
        }
    }

    static func resolveFallbackError(_ previous: Error?, _ current: Error) -> Error {
        // Passive fallback failures must not hide the primary CLI update/sign-in guidance.
        previous ?? current
    }
}

struct AntigravityCLIUsageFetchStrategy: ProviderFetchStrategy {
    let id = "antigravity.cli-usage"
    let kind: ProviderFetchKind = .cli

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        guard let binary = BinaryLocator.resolveAntigravityBinary(env: context.env) else {
            throw AntigravityStatusProbeError.notRunning
        }
        return try await self.fetchUsage(binary: binary, environment: context.env)
    }

    func fetchUsage(
        binary: String,
        environment: [String: String],
        timeout: TimeInterval = 90) async throws -> ProviderFetchResult
    {
        let environment = Self.childEnvironment(environment)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-agy-usage-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let snapshot = try await Self.runUsage(
            binary: binary,
            environment: environment,
            directory: directory,
            timeout: timeout)
        return try self.makeResult(usage: snapshot.toUsageSnapshot(), sourceLabel: "cli")
    }

    static func runUsage(
        binary: String,
        environment: [String: String],
        directory: URL,
        timeout: TimeInterval) async throws -> AntigravityStatusSnapshot
    {
        try Task.checkCancellation()
        let result: SubprocessResult
        do {
            let version = try await Self.agyVersion(
                binary: binary,
                environment: environment,
                directory: directory,
                timeout: min(timeout, 3))
            guard let version, version >= (1, 5, 22)
            else { throw AntigravityStatusProbeError.requiresUpdate }
            // A signed-out refresh must not start an interactive browser login.
            // Reuse the private probe directory; its owner removes the stubs after descendant cleanup.
            var environment = environment
            for command in ["open", "xdg-open"] {
                guard FileManager.default.createFile(
                    atPath: directory.appendingPathComponent(command).path,
                    contents: Data("#!/bin/sh\nexit 1\n".utf8),
                    attributes: [.posixPermissions: 0o700])
                else { throw AntigravityStatusProbeError.cliReportFailed(.launchFailed) }
            }
            environment["PATH"] = directory.path + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
            environment["BROWSER"] = directory.appendingPathComponent("open").path
            result = try await SubprocessRunner.run(
                binary: binary,
                arguments: ["usage", "--json"],
                environment: environment,
                timeout: timeout,
                maxOutputBytes: 1_048_576,
                standardInput: FileHandle.nullDevice,
                currentDirectoryURL: directory,
                reapDescendants: true,
                label: "antigravity-cli-usage")
        } catch let error as SubprocessRunnerError {
            try Task.checkCancellation()
            // Subprocess errors may contain raw stderr; classify them into safe,
            // fixed diagnostics instead of surfacing the process output.
            throw AntigravityCLIPrintFailure.error(for: error)
        }
        try Task.checkCancellation()
        return try AntigravityStatusProbe.parseCLIUsageReport(Data(result.stdout.utf8))
    }

    /// Parses `agy --version`; anything but a plain `major.minor.patch` is unknown.
    static func parseVersion(_ output: String) -> (UInt, UInt, UInt)? {
        let version = output.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = version.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt($0) }
        guard version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil,
              parts.count == 3
        else { return nil }
        return (parts[0], parts[1], parts[2])
    }

    /// The executable version is account-independent; retain only the most recently used binary.
    actor AgyVersionCache {
        static let shared = AgyVersionCache()
        private struct ExecutableIdentity: Equatable {
            let path: String
            let modified: Date
            let size: UInt64
            let inode: UInt64
        }

        private var cached: (identity: ExecutableIdentity, version: (UInt, UInt, UInt))?

        func resolve(
            binary: String,
            probe: @Sendable () async throws -> (UInt, UInt, UInt)?) async throws -> (UInt, UInt, UInt)?
        {
            let path = URL(fileURLWithPath: binary).resolvingSymlinksInPath().path
            guard FileManager.default.isExecutableFile(atPath: path),
                  let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  let modified = attributes[.modificationDate] as? Date,
                  let size = (attributes[.size] as? NSNumber)?.uint64Value,
                  let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
            else { return try await probe() }
            let identity = ExecutableIdentity(path: path, modified: modified, size: size, inode: inode)
            if let cached, cached.identity == identity { return cached.version }
            let version = try await probe()
            try Task.checkCancellation()
            if let version { self.cached = (identity, version) }
            return version
        }
    }

    static func agyVersion(
        binary: String,
        environment: [String: String],
        directory: URL? = nil,
        timeout: TimeInterval = 3,
        maxOutputBytes: Int = 4096,
        versionCache: AgyVersionCache = .shared) async throws -> (UInt, UInt, UInt)?
    {
        try await versionCache.resolve(binary: binary) {
            let result = try await SubprocessRunner.run(
                binary: binary,
                arguments: ["--version"],
                environment: Self.childEnvironment(environment),
                timeout: timeout,
                maxOutputBytes: maxOutputBytes,
                standardInput: FileHandle.nullDevice,
                currentDirectoryURL: directory,
                reapDescendants: true,
                label: "antigravity-cli-version")
            return Self.parseVersion(result.stdout)
        }
    }

    static func childEnvironment(_ environment: [String: String]) -> [String: String] {
        var environment = environment
        for key in [
            "ANTIGRAVITY_OAUTH_CREDENTIALS_JSON",
            "ANTIGRAVITY_OAUTH_CLIENT_ID",
            "ANTIGRAVITY_OAUTH_CLIENT_SECRET",
        ] {
            environment.removeValue(forKey: key)
        }
        environment["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true" // agy ignores "1".
        environment["PATH"] = PathBuilder.effectivePATH(
            purposes: [.tty], env: environment, loginPATH: LoginShellPathCache.shared.current)
        return environment
    }

    func shouldFallback(on error: Error, context: ProviderFetchContext) -> Bool {
        context.sourceMode == .auto && !(error is CancellationError)
    }
}

struct AntigravityOfflineFetchStrategy: ProviderFetchStrategy {
    let id: String = "antigravity.offline"
    let kind: ProviderFetchKind = .localProbe

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        // Cheap file existence check; no SQLite open.
        let homeURL = context.env["HOME"]
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser
        return AntigravityOfflineStore.hasOfflineData(home: homeURL, env: context.env)
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        let homeURL = context.env["HOME"]
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser
        let count = AntigravityOfflineStore.countConversations(home: homeURL, env: context.env)
        guard count > 0 else {
            throw AntigravityStatusProbeError.notRunning
        }
        let window = RateWindow(
            usedPercent: 0,
            windowMinutes: nil,
            resetsAt: nil,
            resetDescription: nil)
        let offlineWindow = NamedRateWindow(
            id: "antigravity-offline-conversations",
            title: "Offline · \(count) conversation" + (count == 1 ? "" : "s"),
            window: window,
            usageKnown: false)
        let snapshot = UsageSnapshot(
            primary: nil,
            secondary: nil,
            tertiary: nil,
            extraRateWindows: [offlineWindow],
            updatedAt: Date(),
            identity: ProviderIdentitySnapshot(
                providerID: .antigravity,
                accountEmail: nil,
                accountOrganization: nil,
                loginMethod: "offline"))
        return self.makeResult(usage: snapshot, sourceLabel: "offline")
    }

    func diagnostic(forPriorFailure error: Error) -> String? {
        "Live Antigravity usage is unavailable; showing offline data. \(Self.reason(for: error))"
    }

    /// Only our own classified descriptions are safe to surface here:
    /// `apiError` messages can embed a raw response body, and foreign error
    /// types (e.g. an unmapped `SubprocessRunnerError`) may carry stderr, so
    /// anything unrecognized reduces to a fixed hint.
    private static func reason(for error: Error) -> String {
        switch error {
        case let probeError as AntigravityStatusProbeError:
            switch probeError {
            case let .apiError(message):
                if message.contains("HTTP 401") || message.contains("HTTP 403") {
                    // Already a fixed CLI sign-in hint.
                    return probeError.localizedDescription
                }
                if let status = message.range(of: #"HTTP \d{3}"#, options: .regularExpression) {
                    return "the usage request failed (\(message[status]))"
                }
                return "the usage request failed"
            // These cases contain only fixed text and typed CLI failure categories.
            case .notRunning, .requiresUpdate, .timedOut, .authenticationRequired, .cliReportFailed:
                return probeError.localizedDescription
            // `parseFailed` carry a free-form message; today
            // every throw site uses a fixed literal, but reduce them anyway so a
            // future dynamic message cannot reach the card.
            case .parseFailed:
                return "check Diagnostics for per-source details"
            }
        case let urlError as URLError:
            // Discard caller-supplied userInfo, which can contain URLs or account details.
            return URLError(urlError.code).localizedDescription
        default:
            return "check Diagnostics for per-source details"
        }
    }

    func shouldFallback(on _: Error, context _: ProviderFetchContext) -> Bool {
        // Offline is terminal; no further fallback.
        false
    }
}
