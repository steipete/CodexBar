import CodexBarCore
import Commander
import Foundation

struct UsageCommandContext {
    let format: OutputFormat
    let includeCredits: Bool
    var sourceModeOverride: ProviderSourceMode?
    let augmentDebug: Bool
    let webDebugDumpHTML: Bool
    let webTimeout: TimeInterval
    let verbose: Bool
    let useColor: Bool
    let resetStyle: ResetTimeDisplayStyle
    let weeklyWorkDays: Int?
    let jsonOnly: Bool
    let includeAllCodexAccounts: Bool
    let fetcher: UsageFetcher
    let claudeFetcher: ClaudeUsageFetcher
    let browserDetection: BrowserDetection
    /// A verifier-only route that invokes the same app provider pipeline while retaining CLI JSON output.
    var providerRuntime: ProviderRuntime = .cli
    var cardLayout: CLICardLayout?
    var sourceLabelSuffix = ""
    /// Serves the menu bar app's cached usage after a locked-keychain fetch failure (SSH sessions, opt-in).
    var usageCacheFallback: (@Sendable (UsageProvider, _ lockedKeychainObserved: Bool, _ terminalError: Error)
        -> CLIUsageCache.Hit?)?

    func withUsageCacheFallback(config: CodexBarConfig) -> UsageCommandContext {
        var context = self
        context.usageCacheFallback = CLIUsageCache.fallbackReader(config: config)
        return context
    }
}

struct UsageCommandOutput {
    var sections: [String] = []
    var payload: [ProviderPayload] = []
    var cards: [CLICardModel] = []
    var cardFailures: [CLICardFailure] = []
    var exitCode: ExitCode = .success
}

private struct CLIDiagnosticError: LocalizedError {
    let message: String

    var errorDescription: String? {
        self.message
    }
}

private struct UsageRenderInput {
    let provider: UsageProvider
    let accountLabel: String?
    let cacheAccountKey: String?
    let version: String?
    let source: String
    let status: ProviderStatusPayload?
    let usage: UsageSnapshot
    let credits: CreditsSnapshot?
    let dashboard: OpenAIDashboardSnapshot?
    let effectiveSourceMode: ProviderSourceMode
    let command: UsageCommandContext
    let diagnostic: String?
    let notes: [String]
    var ageSeconds: Int?
    var error: ProviderErrorPayload?
}

extension UsageCommandOutput {
    mutating func merge(_ other: UsageCommandOutput) {
        self.sections.append(contentsOf: other.sections)
        self.payload.append(contentsOf: other.payload)
        self.cards.append(contentsOf: other.cards)
        self.cardFailures.append(contentsOf: other.cardFailures)
        if other.exitCode != .success {
            self.exitCode = other.exitCode
        }
    }
}

extension CodexBarCLI {
    static func runUsage(_ values: ParsedValues) async {
        let output = Self.resolveUsageOutputPreferences(from: values)
        let config = Self.loadConfig(output: output)
        let provider = Self.decodeProvider(from: values, config: config, output: output)
        let providerList = provider.asList
        let setup = Self.usageFetchSetup(values: values, providers: providerList, output: output)
        let command = setup.command.withUsageCacheFallback(config: config)
        let tokenContext = setup.tokenContext(config: config, output: output)
        let result = await Self.collectUsageOutputs(providers: providerList) { provider in
            await Self.fetchSingleProviderUsageOutput(
                provider: provider,
                includeStatus: setup.includeStatus,
                tokenContext: tokenContext,
                command: command)
        }

        switch output.format {
        case .text:
            if !result.sections.isEmpty { print(result.sections.joined(separator: "\n\n")) }
        case .json:
            if output.toonRequested {
                print(ToonFormatter.encode(result.payload))
            } else {
                Self.printJSON(result.payload, pretty: output.pretty)
            }
        }
        await Self.finishUsageCommand(code: result.exitCode, output: output)
    }

    static func finishUsageCommand(code: ExitCode, output: CLIOutputPreferences) async -> Never {
        // Deliver the result before waiting. Exiting now would close the PTY during Claude's save.
        fflush(nil)
        await TTYCommandRunner.waitForPendingExits()
        exit(code: code, output: output, kind: code == .success ? .runtime : .provider)
    }

    /// Bound provider I/O while preserving the sequential command's output and failure precedence.
    static func collectUsageOutputs(
        providers: [UsageProvider],
        fetch: @escaping @Sendable (UsageProvider) async -> UsageCommandOutput) async -> UsageCommandOutput
    {
        await withTaskGroup(of: (Int, UsageCommandOutput, String).self) { group in
            func enqueue(_ index: Int) {
                group.addTask {
                    let diagnostics = CLIStderrBuffer()
                    let output = await Self.$stderrBuffer.withValue(diagnostics) {
                        // CLI fetching must not clear Keychain cooldowns or authorize prompts.
                        await ProviderInteractionContext.$current.withValue(.background) {
                            await fetch(providers[index])
                        }
                    }
                    return (index, output, diagnostics.contents)
                }
            }
            var next = min(providers.count, 3)
            for index in 0..<next {
                enqueue(index)
            }
            var results = [(UsageCommandOutput, String)?](repeating: nil, count: providers.count)
            for await (index, result, diagnostics) in group {
                results[index] = (result, diagnostics)
                if next < providers.count {
                    enqueue(next)
                    next += 1
                }
            }
            var output = UsageCommandOutput()
            for case let (result, diagnostics)? in results {
                Self.writeStderr(diagnostics)
                output.merge(result)
            }
            return output
        }
    }

    static func fetchSingleProviderUsageOutput(
        provider: UsageProvider,
        includeStatus: Bool,
        tokenContext: TokenAccountCLIContext,
        command: UsageCommandContext) async -> UsageCommandOutput
    {
        let status = includeStatus ? await Self.fetchStatus(for: provider) : nil
        let appAutoVerifier = command.providerRuntime == .app
        if appAutoVerifier {
            // Background app Auto intentionally launches the opaque Claude owner CLI only after a successful
            // user-initiated fetch has established this process's account-scoped availability marker. Recreate
            // that real app lifecycle before exercising the background route; discard the foreground payload.
            var establishmentCommand = command
            establishmentCommand.sourceModeOverride = .cli
            let establishment = await ProviderInteractionContext.$current.withValue(.userInitiated) {
                await Self.fetchUsageOutputs(
                    provider: provider,
                    status: status,
                    tokenContext: tokenContext,
                    command: establishmentCommand)
            }
            if establishment.exitCode != .success {
                return establishment
            }
        }
        var command = command
        // Provider-specific by design: one-shot Claude Auto usage follows the adapter's active slot.
        let config = tokenContext.config.providerConfig(for: .claude)
        if !appAutoVerifier, CLIClaudeSwapCards.isEligible(
            provider: provider,
            integrationEnabled: config?.claudeSwapEnabled == true,
            hasExplicitAccountSelection: tokenContext.selection.usesOverride,
            sourceModeOverride: command.sourceModeOverride ?? tokenContext.preferredSourceMode(for: provider))
        {
            let source = config?.resolvedClaudeSwapSource ?? .claudeSwap
            if let list = try? await ClaudeSwapAccountReader.readAccountList(
                executablePath: CLIClaudeSwapCards.executablePath(from: config), source: source),
                let active = ClaudeSwapAccountProjection.accountSnapshots(
                    from: list,
                    source: source,
                    previousAccounts: ClaudeSwapRetainedUsageStore.load()).first(where: \.isActive),
                let usage = active.snapshot
            {
                let diagnostic = active.error.map(CLIClaudeSwapText.sanitizeDiagnostic)
                let now = Date()
                var notes = diagnostic.map { [$0] } ?? []
                let age = active.usesLastKnownUsage ? max(0, Int(now.timeIntervalSince(usage.updatedAt))) : nil
                if age != nil {
                    notes.append(CLICardsRenderer.lastKnownUsageNote(capturedAt: usage.updatedAt, now: now))
                }
                let unavailable = active.usesLastKnownUsage && !usage.hasRateLimitWindows && usage.providerCost == nil
                var result = UsageCommandOutput()
                Self.appendUsageRenderOutput(
                    UsageRenderInput(
                        provider: provider,
                        accountLabel: CLIClaudeSwapText.sanitizeLabel(active.displayLabel),
                        cacheAccountKey: nil,
                        version: nil,
                        source: source.label,
                        status: status,
                        usage: usage,
                        credits: nil,
                        dashboard: nil,
                        effectiveSourceMode: .auto,
                        command: command,
                        diagnostic: diagnostic,
                        notes: notes,
                        ageSeconds: age,
                        error: unavailable ? Self.makeErrorPayload(
                            code: .failure, message: diagnostic ?? "Usage unavailable.", kind: .provider) : nil),
                    output: &result)
                return result
            }
            command.sourceLabelSuffix = " (\(source.label) fallback)"
        }
        return await Self.fetchUsageOutputs(
            provider: provider,
            status: status,
            tokenContext: tokenContext,
            command: command)
    }

    /// TOON piggybacks on the JSON fetch/render pipeline (same data, denser rendering at print time)
    /// rather than being a first-class `OutputFormat` case, so it doesn't ripple into every other
    /// command's exhaustive `switch format` sites. `toonRequested` also travels on the returned
    /// preferences so early-exit error paths (`Self.exit`, `Self.loadConfig`) render TOON instead of
    /// silently falling back to JSON. `allowsToon` is opt-in here and nowhere else: `cost`, `cache`,
    /// `config`, `hooks`, and `diagnose` advertise only `text | json`, so they keep the legacy
    /// decoder that ignores unrecognized `--format` values.
    static func resolveUsageOutputPreferences(from values: ParsedValues) -> CLIOutputPreferences {
        CLIOutputPreferences.from(values: values, allowsToon: true)
    }

    static func appAutoVerifierArgumentError(
        enabled: Bool,
        providers: [UsageProvider],
        sourceMode: ProviderSourceMode?,
        tokenSelection: TokenAccountCLISelection) -> String?
    {
        guard enabled else { return nil }
        // Provider-specific by design: this hidden verifier recreates Claude's owner-CLI lifecycle only.
        guard providers == [.claude], sourceMode == .auto else {
            return "--app-auto-verifier requires --provider claude --source auto."
        }
        guard !tokenSelection.usesOverride else {
            return "--app-auto-verifier does not accept token-account selection."
        }
        return nil
    }

    static func fetchUsageOutputs(
        provider: UsageProvider,
        status: ProviderStatusPayload?,
        tokenContext: TokenAccountCLIContext,
        command: UsageCommandContext,
        publishPartial: CLIServeOperationCoordinator<UsageCommandOutput>
            .PublishPartial? = nil) async -> UsageCommandOutput
    {
        // Provider-specific by design: Codex can enumerate reconciled live, managed, and profile-home accounts.
        if provider == .codex, command.includeAllCodexAccounts {
            let projection = tokenContext.visibleCodexAccounts()
            let accounts = projection.visibleAccounts
            let selections: [CodexVisibleAccount?] = accounts.isEmpty ? [nil] : accounts.map { Optional($0) }
            return await Self.collectAccountUsage(
                provider: provider,
                // Provider-specific by design: Codex profiles use durable source IDs, not token-account UUIDs.
                accounts: selections.map { $0.map(DashboardUsageAccount.codex) },
                inventoryIncomplete: projection.hasUnreadableAddedAccountStore,
                publishPartial: publishPartial)
            { index in
                await Self.fetchUsageOutput(
                    provider: provider,
                    account: nil,
                    codexVisibleAccount: selections[index],
                    status: status,
                    tokenContext: tokenContext,
                    command: command)
            }
        }

        let accounts: [ProviderTokenAccount]
        do {
            accounts = try tokenContext.resolvedAccounts(
                for: provider,
                sourceMode: command.sourceModeOverride ?? tokenContext.preferredSourceMode(for: provider))
        } catch {
            return Self.usageFailure(
                provider: provider,
                source: command.sourceModeOverride ?? .auto,
                status: status,
                command: command,
                error: error)
        }

        let selections: [ProviderTokenAccount?] = accounts.isEmpty ? [nil] : accounts.map { Optional($0) }
        let data = tokenContext.accountsByProvider[provider]
        let activeID = data.flatMap { $0.accounts.isEmpty ? nil : $0.accounts[$0.clampedActiveIndex()].id }
        return await Self.collectAccountUsage(
            provider: provider,
            accounts: selections.map { account in
                account.map { .token($0, active: $0.id == activeID) }
            },
            minimumDelay: TokenAccountSupportCatalog.support(for: provider)?.minimumDelayBetweenAccountRefreshes,
            publishPartial: publishPartial)
        { index in
            await Self.fetchUsageOutput(
                provider: provider,
                account: selections[index],
                status: status,
                tokenContext: tokenContext,
                command: command)
        }
    }

    static func cliDiagnosticError(provider: UsageProvider, error: Error) -> Error {
        guard let message = OpenCodeGoProviderDescriptor.cliDiagnostic(
            for: provider,
            diagnostic: error.localizedDescription),
            message != error.localizedDescription
        else { return error }
        return CLIDiagnosticError(message: message)
    }

    private static func usageFailure(
        provider: UsageProvider,
        account: (label: String?, cacheKey: String?) = (nil, nil),
        source: ProviderSourceMode,
        status: ProviderStatusPayload?,
        command: UsageCommandContext,
        error: Error,
        kind: CLIErrorKind = .provider,
        attempts: [ProviderFetchAttempt]? = nil) -> UsageCommandOutput
    {
        let displayError = Self.cliDiagnosticError(provider: provider, error: error)
        var output = UsageCommandOutput()
        // Only completed provider attempts carry mapped exit codes and account-qualified diagnostics.
        output.exitCode = attempts == nil ? .failure : Self.mapError(error)
        if command.format == .json {
            output.payload.append(Self.makeProviderErrorPayload(
                provider: provider,
                account: account.label,
                cacheAccountKey: account.cacheKey,
                source: source.rawValue + command.sourceLabelSuffix,
                status: status,
                error: displayError,
                kind: kind))
        } else if command.cardLayout != nil {
            output.cardFailures.append(CLICardFailure(
                provider: provider,
                accountLabel: account.label,
                message: displayError.localizedDescription))
        } else if !command.jsonOnly {
            if attempts != nil, let label = account.label {
                Self.writeStderr("Error (\(provider.rawValue) - \(label)): \(displayError.localizedDescription)\n")
            } else {
                Self.writeStderr("Error: \(displayError.localizedDescription)\n")
            }
            if let attempts,
               let summary = Self.kiloAutoFallbackSummary(provider: provider, sourceMode: source, attempts: attempts)
               ?? Self.antigravityAutoFallbackSummary(provider: provider, sourceMode: source, attempts: attempts)
            {
                Self.writeStderr("\(summary)\n")
            }
        }
        return output
    }

    private static func appendUsageRenderOutput(
        _ input: UsageRenderInput,
        output: inout UsageCommandOutput)
    {
        if input.error != nil { output.exitCode = .failure }
        switch input.command.format {
        case .text:
            if let layout = input.command.cardLayout {
                output.cards.append(CLICardsRenderer.makeCard(CLICardBuildInput(
                    provider: input.provider,
                    snapshot: input.usage,
                    credits: input.credits,
                    source: input.source,
                    status: input.status,
                    notes: input.notes,
                    diagnostic: input.diagnostic,
                    useColor: input.command.useColor,
                    resetStyle: input.command.resetStyle,
                    weeklyWorkDays: input.command.weeklyWorkDays,
                    now: Date()), layout: layout))
            } else {
                var text = CLIRenderer.renderText(
                    provider: input.provider,
                    snapshot: input.usage,
                    credits: input.credits,
                    context: RenderContext(
                        header: Self.makeHeader(
                            provider: input.provider,
                            version: input.version,
                            source: input.source),
                        status: input.status,
                        useColor: input.command.useColor,
                        resetStyle: input.command.resetStyle,
                        weeklyWorkDays: input.command.weeklyWorkDays,
                        notes: input.notes))
                // Provider-specific by design: OpenAI dashboard payloads are behavioral Codex fetch results.
                if let dashboard = input.dashboard, input.provider == .codex, input.effectiveSourceMode.usesWeb {
                    text += "\n" + Self.renderOpenAIWebDashboardText(dashboard)
                }
                output.sections.append(text)
            }
        case .json:
            var usagePayload = ProviderPayload(
                provider: input.provider,
                account: input.accountLabel,
                cacheAccountKey: input.cacheAccountKey,
                version: input.version,
                source: input.source,
                status: input.status,
                usage: input.usage,
                credits: input.credits,
                antigravityPlanInfo: nil,
                openaiDashboard: input.dashboard,
                error: input.error,
                diagnostic: input.diagnostic,
                pace: CLIRenderer.providerPacePayload(
                    provider: input.provider, snapshot: input.usage, weeklyWorkDays: input.command.weeklyWorkDays))
            usagePayload.ageSeconds = input.ageSeconds
            output.payload.append(usagePayload)
        }
    }

    private static func usageRenderDiagnosticAndNotes(
        provider: UsageProvider,
        sourceMode: ProviderSourceMode,
        source: String,
        usage: UsageSnapshot,
        rawDiagnostic: String?) -> (diagnostic: String?, notes: [String])
    {
        let diagnostic = OpenCodeGoProviderDescriptor.cliDiagnostic(for: provider, diagnostic: rawDiagnostic)
        let notes = Self.usageTextNotes(
            provider: provider,
            sourceMode: sourceMode,
            resolvedSourceLabel: source,
            dataConfidence: usage.dataConfidence) + (diagnostic.map { [$0] } ?? [])
        return (diagnostic, notes)
    }

    private static func fetchUsageOutput(
        provider: UsageProvider,
        account: ProviderTokenAccount?,
        codexVisibleAccount: CodexVisibleAccount? = nil,
        status: ProviderStatusPayload?,
        tokenContext: TokenAccountCLIContext,
        command: UsageCommandContext) async -> UsageCommandOutput
    {
        var output = UsageCommandOutput()
        let env = tokenContext.environment(
            base: tokenContext.baseEnvironment,
            provider: provider,
            account: account,
            codexActiveSourceOverride: codexVisibleAccount?.selectionSource)
        let settings = tokenContext.settingsSnapshot(
            for: provider,
            account: account,
            codexActiveSourceOverride: codexVisibleAccount?.selectionSource)
        let configSource = tokenContext.preferredSourceMode(for: provider)
        let baseSource = command.sourceModeOverride ?? configSource
        let effectiveSourceMode = tokenContext.effectiveSourceMode(
            base: baseSource,
            provider: provider,
            account: account)
        let cacheAccountKey = Self.usageCacheAccountKey(
            provider: provider,
            account: account,
            codexVisibleAccount: codexVisibleAccount)

        // Provider-specific by design: Codex PAT User-Agent needs the CLI version before the fetch starts.
        let resolvedCLIVersion = provider == .codex
            ? Self.detectVersion(for: provider, browserDetection: command.browserDetection)
            : nil
        let fetchContext = ProviderFetchContext(
            runtime: command.providerRuntime,
            sourceMode: effectiveSourceMode,
            includeCredits: command.includeCredits,
            requiresOptionalUsageCompleteness: true,
            webTimeout: command.webTimeout,
            webDebugDumpHTML: command.webDebugDumpHTML,
            verbose: command.verbose,
            env: env,
            settings: settings,
            fetcher: tokenContext.fetcher(base: command.fetcher, provider: provider, env: env),
            claudeFetcher: command.claudeFetcher,
            browserDetection: command.browserDetection,
            selectedTokenAccountID: account?.id,
            tokenAccountTokenUpdater: tokenContext.tokenUpdater(for: account),
            providerManualTokenUpdater: tokenContext.manualTokenUpdater(),
            settingsWriter: Self.pluginSettingsWriter(provider: provider, config: tokenContext.config),
            resolvedCLIVersion: resolvedCLIVersion)
        #if !os(macOS)
        if await Self.sourceModeRequiresWebSupport(provider: provider, context: fetchContext) {
            return Self.usageFailure(
                provider: provider,
                account: (account?.label ?? codexVisibleAccount?.menuDisplayName, cacheAccountKey),
                source: effectiveSourceMode,
                status: status,
                command: command,
                error: NSError(domain: "CodexBarCLI", code: 1, userInfo: [
                    NSLocalizedDescriptionKey:
                        "Error: selected source requires web support and is only supported on macOS.",
                ]),
                kind: .runtime)
        }
        #endif
        let (outcome, lockedKeychainObserved) = await CLIUsageCache.observingLockedKeychain {
            await Self.fetchProviderUsage(provider: provider, context: fetchContext)
        }
        if command.verbose, !command.jsonOnly {
            Self.printFetchAttempts(provider: provider, attempts: outcome.attempts)
        }

        switch outcome.result {
        case let .success(result):
            await Self.emitAugmentDebugIfNeeded(provider: provider, command: command)

            var usage = result.usage.scoped(to: provider)
            if let account {
                usage = usage.withAccountLabel(account.label, for: provider)
            } else if let codexVisibleAccount {
                usage = tokenContext.applyCodexVisibleAccountLabel(usage, account: codexVisibleAccount)
            }

            var dashboard = result.dashboard
            // Provider-specific by design: JSON preserves Codex's optional behavioral dashboard payload.
            if dashboard == nil, command.format == .json, provider == .codex {
                dashboard = Self.loadOpenAIDashboardIfAvailable(
                    usage: usage,
                    sourceLabel: result.sourceLabel,
                    context: fetchContext)
            }

            let shouldDetectVersion = Self.shouldDetectVersion(
                provider: provider, result: result, cardLayout: command.cardLayout)
            let version = Self.normalizeVersion(
                raw: shouldDetectVersion
                    ? (resolvedCLIVersion
                        ?? Self.detectVersion(for: provider, browserDetection: command.browserDetection))
                    : nil)
            let source = result.sourceLabel + command.sourceLabelSuffix
            let (diagnostic, notes) = Self.usageRenderDiagnosticAndNotes(
                provider: provider,
                sourceMode: effectiveSourceMode,
                source: source,
                usage: usage,
                rawDiagnostic: result.diagnostic)

            Self.appendUsageRenderOutput(
                UsageRenderInput(
                    provider: provider,
                    accountLabel: account?.label ?? codexVisibleAccount?.menuDisplayName,
                    cacheAccountKey: cacheAccountKey,
                    version: version,
                    source: source,
                    status: status,
                    usage: usage,
                    credits: result.credits,
                    dashboard: dashboard,
                    effectiveSourceMode: effectiveSourceMode,
                    command: command,
                    diagnostic: diagnostic,
                    notes: notes),
                output: &output)
        case let .failure(error):
            // Only a default-account fetch without `--source` whose terminal failure is a credential-access one
            // after a locked keychain read falls back to the cache.
            if command.sourceModeOverride == nil, !tokenContext.selection.usesOverride,
               account == nil, codexVisibleAccount == nil,
               let hit = command.usageCacheFallback?(provider, lockedKeychainObserved, error)
            {
                let usage = hit.entry.usage.scoped(to: provider)
                let source = "codexbar-app" + command.sourceLabelSuffix
                let appNote = "Cached by the CodexBar app (the keychain was unavailable here). "
                    + UsageFormatter.updatedString(from: usage.updatedAt)
                Self.appendUsageRenderOutput(
                    UsageRenderInput(
                        provider: provider,
                        accountLabel: nil,
                        cacheAccountKey: nil,
                        version: nil,
                        source: source,
                        status: status,
                        usage: usage,
                        credits: nil,
                        dashboard: nil,
                        effectiveSourceMode: effectiveSourceMode,
                        command: command,
                        diagnostic: nil,
                        notes: Self.usageTextNotes(
                            provider: provider,
                            sourceMode: effectiveSourceMode,
                            resolvedSourceLabel: source,
                            dataConfidence: usage.dataConfidence) + [appNote],
                        ageSeconds: hit.ageSeconds),
                    output: &output)
                break
            }
            return Self.usageFailure(
                provider: provider,
                account: (account?.label ?? codexVisibleAccount?.menuDisplayName, cacheAccountKey),
                source: effectiveSourceMode,
                status: status,
                command: command,
                error: error,
                attempts: outcome.attempts)
        }

        return output
    }

    static func shouldDetectVersion(
        provider: UsageProvider,
        result: ProviderFetchResult,
        cardLayout: CLICardLayout? = nil) -> Bool
    {
        // Cards omit the version. Codex still resolves its User-Agent before the fetch.
        guard cardLayout == nil else { return false }
        let descriptor = ProviderDescriptorRegistry.descriptor(for: provider)
        guard descriptor.cli.versionDetector != nil, result.strategyKind != .webDashboard else { return false }
        // Provider-specific by design: Claude OAuth is in-process and has no CLI version to report.
        return !(provider == .claude && result.strategyKind == .oauth)
    }

    private static func emitAugmentDebugIfNeeded(
        provider: UsageProvider,
        command: UsageCommandContext) async
    {
        // Provider-specific by design: --augment-debug emits Augment's explicit diagnostic dump.
        guard command.augmentDebug, provider == .augment else { return }
        #if os(macOS)
        let dump = await AugmentStatusProbe.latestDumps()
        if command.format == .text, !dump.isEmpty, !command.jsonOnly {
            Self.writeStderr("Augment API responses:\n\(dump)\n")
        }
        #endif
    }

    static func usageCacheAccountKey(
        provider _: UsageProvider,
        account: ProviderTokenAccount?,
        codexVisibleAccount: CodexVisibleAccount?) -> String?
    {
        if let account {
            return "token:\(account.id.uuidString.lowercased())"
        }
        if let codexVisibleAccount {
            if let workspaceAccountID = codexVisibleAccount.workspaceAccountID?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                !workspaceAccountID.isEmpty,
                !codexVisibleAccount.email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                let email = codexVisibleAccount.email
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                return "codex:workspace:\(workspaceAccountID):email:\(email)"
            }
            if let storedAccountID = codexVisibleAccount.storedAccountID {
                return "codex:stored:\(storedAccountID.uuidString.lowercased())"
            }
            if let authFingerprint = codexVisibleAccount.authFingerprint {
                return "codex:auth:\(authFingerprint)"
            }
            return nil
        }
        return nil
    }

    static func sourceModeRequiresWebSupport(
        provider: UsageProvider,
        context: ProviderFetchContext) async -> Bool
    {
        let descriptor = ProviderDescriptorRegistry.descriptor(for: provider)
        guard context.sourceMode.usesWeb, !descriptor.fetchPlan.hasDirectWebSource(context) else { return false }
        if descriptor.cli.isBrowserSupportExempt(
            sourceMode: context.sourceMode,
            environment: context.env,
            settings: context.settings)
        {
            return false
        }
        if context.sourceMode == .web { return true }
        guard descriptor.fetchPlan.sourceModes.contains(.web) else { return false }
        let strategies = await descriptor.fetchPlan.pipeline.resolveStrategies(context)
        for strategy in strategies where strategy.kind != .web && strategy.kind != .webDashboard {
            if await strategy.isAvailable(context) { return false }
        }
        return true
    }
}

extension CodexBarCLI {
    fileprivate static func pluginSettingsWriter(
        provider: UsageProvider,
        config: CodexBarConfig) -> ProviderFetchContext.SettingsWriter
    {
        let expected = config.providerConfig(for: provider.instanceID)
        return { target, values in
            guard target == provider else { return .stale }
            return await ProviderPluginConfigWriter.shared.save(
                provider: target,
                values: values,
                expected: expected,
                store: CodexBarConfigStore())
        }
    }
}
