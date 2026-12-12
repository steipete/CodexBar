import Foundation

public struct ClaudeStatusSnapshot: Sendable {
    public let sessionPercentLeft: Int?
    public let weeklyPercentLeft: Int?
    public let opusPercentLeft: Int?
    public let extraRateWindows: [NamedRateWindow]
    public let accountEmail: String?
    public let accountOrganization: String?
    public let loginMethod: String?
    public let primaryResetDescription: String?
    public let secondaryResetDescription: String?
    public let opusResetDescription: String?
    public let rawText: String
    public let providerCost: ProviderCostSnapshot?

    public init(
        sessionPercentLeft: Int?,
        weeklyPercentLeft: Int?,
        opusPercentLeft: Int?,
        accountEmail: String?,
        accountOrganization: String?,
        loginMethod: String?,
        primaryResetDescription: String?,
        secondaryResetDescription: String?,
        opusResetDescription: String?,
        rawText: String,
        extraRateWindows: [NamedRateWindow] = [],
        providerCost: ProviderCostSnapshot? = nil)
    {
        self.sessionPercentLeft = sessionPercentLeft
        self.weeklyPercentLeft = weeklyPercentLeft
        self.opusPercentLeft = opusPercentLeft
        self.extraRateWindows = extraRateWindows
        self.accountEmail = accountEmail
        self.accountOrganization = accountOrganization
        self.loginMethod = loginMethod
        self.primaryResetDescription = primaryResetDescription
        self.secondaryResetDescription = secondaryResetDescription
        self.opusResetDescription = opusResetDescription
        self.rawText = rawText
        self.providerCost = providerCost
    }
}

public struct ClaudeAccountIdentity: Sendable {
    public let accountEmail: String?
    public let accountOrganization: String?
    public let loginMethod: String?

    public init(accountEmail: String?, accountOrganization: String?, loginMethod: String?) {
        self.accountEmail = accountEmail
        self.accountOrganization = accountOrganization
        self.loginMethod = loginMethod
    }
}

public enum ClaudeStatusProbeError: LocalizedError, Sendable {
    case claudeNotInstalled
    case authenticationFailed(String)
    case parseFailed(String)
    case timedOut

    public var errorDescription: String? {
        switch self {
        case .claudeNotInstalled:
            "Claude CLI is not installed or not on PATH."
        case let .authenticationFailed(message):
            message
        case let .parseFailed(msg):
            "Could not parse Claude usage: \(msg)"
        case .timedOut:
            "Claude usage probe timed out."
        }
    }
}

/// Runs `claude` inside a PTY, sends `/usage`, and parses the rendered text panel.
public struct ClaudeStatusProbe: Sendable {
    public static let subscriptionQuotaUnavailableDescription =
        "Claude CLI /usage returned a subscription notice without session quota data. " +
        "Local cost and token history remain available."

    private static let usageInsightsMarker = "What's contributing to your limits usage?"

    public var claudeBinary: String = "claude"
    public var timeout: TimeInterval = 20.0
    public var keepCLISessionsAlive: Bool = false
    @ProcessEnvironment public var environment: [String: String] = ProcessInfo.processInfo.environment
    // Claude's interactive process binds account state at launch. Cross-refresh reuse is permitted only because the
    // session actor also requires the hashed config-root + active-account scope to match.
    static let accountScopedSessionReuseEnabled = true
    private static let log = CodexBarLog.logger(LogCategories.provider(.claude, scope: "probe"))
    #if DEBUG
    public typealias FetchOverride = @Sendable (String, TimeInterval, Bool) async throws -> ClaudeStatusSnapshot
    @TaskLocal static var fetchOverride: FetchOverride?
    /// Stands in for CodexBar's dedicated probe directory, so tests never use the real Application Support folder.
    @TaskLocal static var dedicatedProbeDirectoryOverrideForTesting: URL?
    #endif

    public init(
        claudeBinary: String = "claude",
        timeout: TimeInterval = 20.0,
        keepCLISessionsAlive: Bool = false,
        environment: [String: String] = ProcessInfo.processInfo.environment)
    {
        self.claudeBinary = claudeBinary
        self.timeout = timeout
        self.keepCLISessionsAlive = keepCLISessionsAlive
        self.environment = environment
    }

    #if DEBUG
    public static var currentFetchOverrideForTesting: FetchOverride? {
        self.fetchOverride
    }

    public static func withFetchOverrideForTesting<T>(
        _ override: FetchOverride?,
        operation: () async throws -> T) async rethrows -> T
    {
        try await self.$fetchOverride.withValue(override) {
            try await operation()
        }
    }

    public static func withFetchOverrideForTesting<T>(
        _ override: FetchOverride?,
        operation: () async -> T) async -> T
    {
        await self.$fetchOverride.withValue(override) {
            await operation()
        }
    }
    #endif

    public func fetch() async throws -> ClaudeStatusSnapshot {
        let resolved = Self.resolvedBinaryPath(binaryName: self.claudeBinary, environment: self.environment)
        guard let resolved, Self.isBinaryAvailable(resolved) else {
            throw ClaudeStatusProbeError.claudeNotInstalled
        }

        // Run commands sequentially through a shared Claude session to avoid warm-up churn.
        let timeout = self.timeout
        let keepAlive = Self.shouldKeepCLISessionAlive(requested: self.keepCLISessionsAlive)
        let accountScope = ClaudeAccountProfile.sessionScope(environment: self.environment)
        #if DEBUG
        if let override = Self.fetchOverride {
            return try await override(resolved, timeout, keepAlive)
        }
        #endif
        do {
            var usage = try await Self.capture(
                subcommand: "/usage",
                binary: resolved,
                accountScope: accountScope,
                timeout: timeout,
                environment: self.environment)
            if !Self.usageOutputLooksRelevant(usage) {
                Self.log.debug("Claude CLI /usage looked like startup output; retrying once")
                usage = try await Self.capture(
                    subcommand: "/usage",
                    binary: resolved,
                    accountScope: accountScope,
                    timeout: max(timeout, 14),
                    environment: self.environment)
            }
            // `/status` only enriches a valid usage snapshot with identity. Terminal usage errors and loading stalls
            // cannot be repaired by it, so fail now instead of paying for another interactive CLI round trip.
            _ = try Self.parse(text: usage)
            let status = try? await Self.capture(
                subcommand: "/status",
                binary: resolved,
                accountScope: accountScope,
                timeout: min(timeout, 12),
                environment: self.environment)
            let snap = try Self.parse(text: usage, statusText: status)

            Self.log.info("Claude CLI scrape ok", metadata: [
                "sessionPercentLeft": "\(snap.sessionPercentLeft ?? -1)",
                "weeklyPercentLeft": "\(snap.weeklyPercentLeft ?? -1)",
                "opusPercentLeft": "\(snap.opusPercentLeft ?? -1)",
            ])
            if !keepAlive {
                await Self.resetTransientCLISessionAndCleanupProbeArtifacts(environment: self.environment)
            }
            return snap
        } catch {
            if !keepAlive {
                await Self.resetTransientCLISessionAndCleanupProbeArtifacts(environment: self.environment)
            }
            throw error
        }
    }

    private static func resetTransientCLISessionAndCleanupProbeArtifacts(environment: [String: String]) async {
        await ClaudeCLISession.current.reset()
        let removed = ClaudeProbeSessionArtifactCleaner.cleanupProbeSessionArtifacts(environment: environment)
        guard !removed.isEmpty else { return }
        Self.log.debug("Claude probe session artifacts removed", metadata: ["count": "\(removed.count)"])
    }

    static func shouldKeepCLISessionAlive(requested: Bool) -> Bool {
        requested && self.accountScopedSessionReuseEnabled
    }
}

extension ClaudeStatusProbe {
    // MARK: - Parsing helpers

    private static func cleanCapture(_ text: String) -> String {
        // Keep the heading to classify insights-only reports, but exclude tool names and usage-share percentages.
        let rendered = ClaudeCLIScreen.render(text, preservePlainReports: true)
        guard let insights = rendered.range(of: self.usageInsightsMarker, options: .caseInsensitive)
        else { return rendered }
        return String(rendered[..<insights.upperBound])
    }

    private struct LabelSearchContext {
        let lines: [String]
        let normalizedLines: [String]
        let normalizedData: Data

        init(text: String) {
            self.lines = text.components(separatedBy: .newlines)
            self.normalizedLines = self.lines.map { ClaudeStatusProbe.normalizedForLabelSearch($0) }
            let normalized = ClaudeStatusProbe.normalizedForLabelSearch(text)
            self.normalizedData = Data(normalized.utf8)
        }

        func contains(_ needle: String) -> Bool {
            self.normalizedData.range(of: Data(needle.utf8)) != nil
        }
    }

    public static func parse(text: String, statusText: String? = nil) throws -> ClaudeStatusSnapshot {
        let clean = Self.cleanCapture(text)
        let statusClean = statusText.map(Self.cleanCapture)
        guard !clean.isEmpty else { throw ClaudeStatusProbeError.timedOut }

        let shouldDump = ProcessInfo.processInfo.environment["DEBUG_CLAUDE_DUMP"] == "1"

        if let usageError = self.extractUsageError(text: clean) {
            Self.dumpIfNeeded(
                enabled: shouldDump,
                reason: "usageError: \(usageError)",
                usage: clean,
                status: statusText)
            throw self.usageProbeError(message: usageError)
        }

        let latestUsagePanel = self.trimToLatestUsagePanel(clean)
        if self.isUsageStillLoading(text: latestUsagePanel ?? clean) {
            Self.dumpIfNeeded(
                enabled: shouldDump,
                reason: "usage still loading",
                usage: clean,
                status: statusText)
            throw ClaudeStatusProbeError.parseFailed("Claude CLI /usage is still loading usage data.")
        }

        // Claude CLI renders /usage as a TUI. Our PTY capture includes earlier screen fragments (including a status
        // line
        // with a "0%" context meter) before the usage panel is drawn. To keep parsing stable, trim to the last
        // Settings/Usage panel when present.
        let usagePanelText = latestUsagePanel ?? clean
        let labelContext = LabelSearchContext(text: usagePanelText)

        var sessionPct = self.extractPercent(labelSubstring: "Current session", context: labelContext)
        let weeklyPct = self.extractPercent(labelSubstring: "Current week (all models)", context: labelContext)
        let opusLabels = [
            "Current week (Opus)",
            "Current week (Sonnet only)",
            "Current week (Sonnet)",
        ]
        let opusPct = self.extractPercent(labelSubstrings: opusLabels, context: labelContext)

        // Fallback: order-based percent scraping when labels are present but the surrounding layout moved.
        // Only apply the fallback when the corresponding label exists in the rendered panel; enterprise accounts
        // may omit the weekly panel entirely, and we should treat that as "unavailable" rather than guessing.
        let weeklyModels = Set(labelContext.lines.compactMap(self.weeklyModelName).map(self.normalizedForLabelSearch))
        let hasAllModelsWeeklyLabel = weeklyModels.contains(where: self.isAllModelsWeeklyModel)
        let opusModels = Set(opusLabels.compactMap(self.weeklyModelName).map(self.normalizedForLabelSearch))
        let hasOpusLabel = !weeklyModels.isDisjoint(with: opusModels)

        // Without a session row, the first percentage belongs to a weekly window. A near-complete
        // Current session label still allows recovery from a garbled TUI row ("Curretsession").
        let hasSessionLabel = labelContext.normalizedLines.contains { self.editDistance($0, "currentsession") <= 1 }
        if sessionPct == nil, hasSessionLabel {
            sessionPct = self.allPercents(usagePanelText).first
        }

        let identity = Self.extractIdentity(usageText: clean, statusText: statusClean)

        let sessionReset = self.extractReset(labelSubstring: "Current session", context: labelContext)
        let weeklyReset = hasAllModelsWeeklyLabel
            ? self.extractReset(labelSubstring: "Current week (all models)", context: labelContext)
            : nil
        let opusReset = hasOpusLabel
            ? self.extractReset(labelSubstrings: opusLabels, context: labelContext)
            : nil
        let scopedWeeklyUsages = self.extractScopedWeeklyUsages(context: labelContext)
        let extraRateWindows = self.extraRateWindows(
            fromScopedWeeklyUsages: scopedWeeklyUsages,
            fallbackResetDescription: weeklyReset)

        let rendered = ClaudeCLIScreen.render(text, preservePlainReports: true)
        let providerCost = ClaudeCLISpendCapParser.parse(Self.trimToLatestUsagePanel(rendered) ?? rendered)
        guard sessionPct != nil || weeklyPct != nil || opusPct != nil || !extraRateWindows.isEmpty
            || providerCost != nil
        else {
            Self.dumpIfNeeded(
                enabled: shouldDump,
                reason: "missing session label",
                usage: clean,
                status: statusText)
            if shouldDump {
                let tail = usagePanelText.suffix(1800)
                let snippet = tail.isEmpty ? "(empty)" : String(tail)
                throw ClaudeStatusProbeError.parseFailed(
                    "Missing Current session.\n\n--- Clean usage tail ---\n\(snippet)")
            }
            throw ClaudeStatusProbeError.parseFailed("Missing Current session.")
        }

        return ClaudeStatusSnapshot(
            sessionPercentLeft: sessionPct,
            weeklyPercentLeft: weeklyPct,
            opusPercentLeft: opusPct,
            accountEmail: identity.accountEmail,
            accountOrganization: identity.accountOrganization,
            loginMethod: identity.loginMethod,
            primaryResetDescription: sessionReset,
            secondaryResetDescription: weeklyReset,
            opusResetDescription: opusReset,
            rawText: text + (statusText ?? ""),
            extraRateWindows: extraRateWindows,
            providerCost: providerCost)
    }

    public static func parseIdentity(usageText: String?, statusText: String?) -> ClaudeAccountIdentity {
        let usageClean = usageText.map(Self.cleanCapture) ?? ""
        let statusClean = statusText.map(Self.cleanCapture)
        return self.extractIdentity(usageText: usageClean, statusText: statusClean)
    }

    public static func fetchIdentity(
        timeout: TimeInterval = 12.0,
        environment: [String: String] = ProcessInfo.processInfo.environment) async throws -> ClaudeAccountIdentity
    {
        let resolved = self.resolvedBinaryPath(binaryName: "claude", environment: environment)
        guard let resolved, self.isBinaryAvailable(resolved) else {
            throw ClaudeStatusProbeError.claudeNotInstalled
        }
        let statusText = try await Self.capture(
            subcommand: "/status",
            binary: resolved,
            accountScope: ClaudeAccountProfile.sessionScope(environment: environment),
            timeout: timeout,
            environment: environment)
        return Self.parseIdentity(usageText: nil, statusText: statusText)
    }

    public static func touchOAuthAuthPath(
        timeout: TimeInterval = 8,
        environment: [String: String] = ProcessInfo.processInfo.environment) async throws
    {
        let resolved = self.resolvedBinaryPath(binaryName: "claude", environment: environment)
        guard let resolved, self.isBinaryAvailable(resolved) else {
            throw ClaudeStatusProbeError.claudeNotInstalled
        }
        do {
            // Use a more robust capture configuration than the standard `/status` scrape:
            // - Avoid the short idle-timeout which can terminate the session while CLI auth checks are still running.
            // - We intentionally do not parse output here; success is "the command ran without timing out".
            _ = try await ClaudeCLISession.current.capture(
                subcommand: "/status",
                binary: resolved,
                accountScope: ClaudeAccountProfile.sessionScope(environment: environment),
                timeout: timeout,
                environment: environment,
                idleTimeout: nil,
                stopOnSubstrings: [],
                settleAfterStop: 0.8,
                sendEnterEvery: 0.8)
            await ClaudeCLISession.current.reset()
        } catch {
            await ClaudeCLISession.current.reset()
            throw error
        }
    }

    public static func isClaudeBinaryAvailable(
        environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool
    {
        let resolved = self.resolvedBinaryPath(binaryName: "claude", environment: environment)
        return self.isBinaryAvailable(resolved)
    }

    private static func extractPercent(labelSubstring: String, context: LabelSearchContext) -> Int? {
        // Prefer an exact label match; only fall back to a fuzzy (garbled-capture) match when no exact
        // copy yields a value, so a clean row always wins over a corrupted duplicate regardless of order.
        self.extractPercent(labelSubstring: labelSubstring, context: context, allowFuzzy: false)
            ?? self.extractPercent(labelSubstring: labelSubstring, context: context, allowFuzzy: true)
    }

    private static func extractPercent(
        labelSubstring: String,
        context: LabelSearchContext,
        allowFuzzy: Bool) -> Int?
    {
        let lines = context.lines
        let label = self.normalizedForLabelSearch(labelSubstring)
        for (idx, line) in lines.enumerated() {
            let normalizedLine = context.normalizedLines[idx]
            guard self.matchesLabel(
                line: line,
                normalizedLine: normalizedLine,
                labelSubstring: labelSubstring,
                normalizedLabel: label,
                allowFuzzy: allowFuzzy)
            else { continue }

            // Claude's usage panel can take a moment to render percentages (especially on enterprise accounts),
            // so scan a larger window than the original 3–4 lines.
            let window = lines.dropFirst(idx).prefix(12)
            for candidate in window {
                if self.crossesLabelBoundary(
                    line: candidate,
                    labelSubstring: labelSubstring,
                    normalizedLabel: label,
                    allowFuzzy: allowFuzzy)
                {
                    break
                }
                if let pct = self.percentFromLine(candidate) {
                    return pct
                }
            }
        }
        return nil
    }

    private static func usageOutputLooksRelevant(_ text: String) -> Bool {
        let normalized = ClaudeCLIScreen.render(text, preservePlainReports: true).lowercased()
            .filter { !$0.isWhitespace }
        return normalized.contains("currentsession")
            || normalized.contains("currentweek")
            || normalized.contains("usagecredits")
            || normalized.contains("loadingusage")
            || normalized.contains("failedtoloadusagedata")
            || self.usageCaptureHasSubscriptionNotice(normalized)
    }

    private static func extractPercent(labelSubstrings: [String], context: LabelSearchContext) -> Int? {
        labelSubstrings.lazy.compactMap { self.extractPercent(labelSubstring: $0, context: context) }.first
    }

    private struct ScopedWeeklyUsage {
        let modelName: String
        let percentLeft: Int
        let resetDescription: String?
    }

    private static func extractScopedWeeklyUsages(context: LabelSearchContext) -> [ScopedWeeklyUsage] {
        var usageIndexByModel: [String: Int] = [:]
        var usages: [ScopedWeeklyUsage] = []
        for (index, line) in context.lines.enumerated() {
            guard let modelName = self.weeklyModelName(from: line) else { continue }
            let normalizedModel = self.normalizedForLabelSearch(modelName)
            guard !normalizedModel.isEmpty, !self.isAllModelsWeeklyModel(normalizedModel) else { continue }

            let window = context.lines.dropFirst(index).prefix(14)
            var percentLeft: Int?
            var resetDescription: String?
            for candidate in window {
                if self.crossesLabelBoundary(
                    line: candidate,
                    labelSubstring: line,
                    normalizedLabel: self.normalizedForLabelSearch(line))
                {
                    break
                }
                if percentLeft == nil {
                    percentLeft = self.percentFromLine(candidate)
                }
                if resetDescription == nil {
                    resetDescription = self.resetFromLine(candidate)
                }
            }
            guard let percentLeft else { continue }
            let usage = ScopedWeeklyUsage(
                modelName: modelName,
                percentLeft: percentLeft,
                resetDescription: resetDescription)
            if let existingIndex = usageIndexByModel[normalizedModel] {
                usages[existingIndex] = usage
            } else {
                usageIndexByModel[normalizedModel] = usages.endIndex
                usages.append(usage)
            }
        }
        return usages
    }

    private static func extraRateWindows(
        fromScopedWeeklyUsages usages: [ScopedWeeklyUsage],
        fallbackResetDescription: String?) -> [NamedRateWindow]
    {
        usages.compactMap { usage in
            let normalizedModel = self.normalizedForLabelSearch(usage.modelName)
            guard normalizedModel != "opus",
                  normalizedModel != "sonnet",
                  normalizedModel != "sonnetonly"
            else { return nil }

            let usedPercent = max(0, min(100, 100 - Double(usage.percentLeft)))
            let modelTitle = normalizedModel.hasSuffix("only")
                ? usage.modelName
                : "\(usage.modelName) only"
            let resetDescription = usage.resetDescription ?? fallbackResetDescription
            return NamedRateWindow(
                id: "claude-weekly-scoped-\(self.slug(usage.modelName))",
                title: modelTitle,
                window: RateWindow(
                    usedPercent: usedPercent,
                    windowMinutes: 7 * 24 * 60,
                    resetsAt: self.parseResetDate(
                        from: resetDescription,
                        expectedWindow: 7 * 24 * 60 * 60),
                    resetDescription: resetDescription))
        }
    }

    private static func slug(_ value: String) -> String {
        var result = ""
        var lastWasDash = false
        for scalar in value.lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                result.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if !lastWasDash {
                result.append("-")
                lastWasDash = true
            }
        }
        return result.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    private static func percentFromLine(_ line: String, assumeRemainingWhenUnclear: Bool = false) -> Int? {
        if self.isLikelyStatusContextLine(line) {
            return nil
        }

        // Allow optional Unicode whitespace before % to handle CLI formatting changes.
        let pattern = #"([0-9]{1,3}(?:\.[0-9]+)?)\p{Zs}*%"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        guard let match = regex.firstMatch(in: line, options: [], range: range),
              match.numberOfRanges >= 2,
              let valRange = Range(match.range(at: 1), in: line)
        else { return nil }
        let rawVal = Double(line[valRange]) ?? 0
        let clamped = max(0, min(100, rawVal))
        let lower = line.lowercased()
        let usedKeywords = ["used", "spent", "consumed"]
        let remainingKeywords = ["left", "remaining", "available"]
        if usedKeywords.contains(where: lower.contains) {
            return Int(max(0, min(100, 100 - clamped)).rounded())
        }
        if remainingKeywords.contains(where: lower.contains) {
            return Int(clamped.rounded())
        }
        return assumeRemainingWhenUnclear ? Int(clamped.rounded()) : nil
    }

    private static func isLikelyStatusContextLine(_ line: String) -> Bool {
        guard line.contains("|") else { return false }
        let lower = line.lowercased()
        let modelTokens = ["opus", "sonnet", "haiku", "default"]
        return modelTokens.contains(where: lower.contains)
    }

    private static func extractFirst(pattern: String, text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges >= 2,
              let r = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[r]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractIdentity(usageText: String, statusText: String?) -> ClaudeAccountIdentity {
        let emailPatterns = [
            #"(?i)Account:\s+([^\s@]+@[^\s@]+)"#,
            #"(?i)Email:\s+([^\s@]+@[^\s@]+)"#,
        ]
        let looseEmailPatterns = [
            #"(?i)Account:\s+(\S+)"#,
            #"(?i)Email:\s+(\S+)"#,
        ]
        let email = emailPatterns
            .compactMap { self.extractFirst(pattern: $0, text: usageText) }
            .first
            ?? emailPatterns
            .compactMap { self.extractFirst(pattern: $0, text: statusText ?? "") }
            .first
            ?? looseEmailPatterns
            .compactMap { self.extractFirst(pattern: $0, text: usageText) }
            .first
            ?? looseEmailPatterns
            .compactMap { self.extractFirst(pattern: $0, text: statusText ?? "") }
            .first
            ?? self.extractFirst(
                pattern: #"(?i)[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#,
                text: usageText)
            ?? self.extractFirst(
                pattern: #"(?i)[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#,
                text: statusText ?? "")
        let orgPatterns = [
            #"(?i)Org:\s*(.+)"#,
            #"(?i)Organization:\s*(.+)"#,
        ]
        let orgRaw = orgPatterns
            .compactMap { self.extractFirst(pattern: $0, text: usageText) }
            .first
            ?? orgPatterns
            .compactMap { self.extractFirst(pattern: $0, text: statusText ?? "") }
            .first
        let org: String? = {
            guard let orgText = orgRaw?.trimmingCharacters(in: .whitespacesAndNewlines), !orgText.isEmpty else {
                return nil
            }
            // Suppress org if it’s just the email prefix (common in CLI panels).
            if let email, orgText.lowercased().hasPrefix(email.lowercased()) {
                return nil
            }
            return orgText
        }()
        // Prefer explicit login method from /status, then fall back to /usage header heuristics.
        let login = self.extractLoginMethod(text: statusText ?? "") ?? self.extractLoginMethod(text: usageText)
        return ClaudeAccountIdentity(accountEmail: email, accountOrganization: org, loginMethod: login)
    }

    private static func extractUsageError(text: String) -> String? {
        if let jsonHint = self.extractUsageErrorJSON(text: text) {
            return jsonHint
        }

        let lower = text.lowercased()
        let compact = lower.filter { !$0.isWhitespace }
        if lower.contains("do you trust the files in this folder?"), !lower.contains("current session") {
            let folder = self.extractFirst(
                pattern: #"Do you trust the files in this folder\?\s*(?:\r?\n)+\s*([^\r\n]+)"#,
                text: text)
            let folderHint = folder.flatMap { value in
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            if let folderHint {
                return """
                Claude CLI is waiting for a folder trust prompt (\(folderHint)). CodexBar tries to auto-accept this, \
                but if it keeps appearing run: `cd "\(folderHint)" && claude` and choose “Yes, proceed”, then retry.
                """
            }
            return """
            Claude CLI is waiting for a folder trust prompt. CodexBar tries to auto-accept this, but if it keeps \
            appearing open `claude` once, choose “Yes, proceed”, then retry.
            """
        }
        let failureLine = self.usageFailureLine(text: text)?.lowercased() ?? ""
        if failureLine.contains("token_expired") || failureLine.contains("token has expired") {
            return "Claude CLI token expired. Run `claude login` to refresh."
        }
        if failureLine.contains("authentication_error") {
            return "Claude CLI authentication error. Run `claude login`."
        }
        let compactFailureLine = failureLine.filter { !$0.isWhitespace }
        if failureLine.contains("rate_limit_error")
            || failureLine.contains("rate limited")
            || compactFailureLine.contains("ratelimited")
        {
            return "Claude CLI usage endpoint is rate limited right now. Please try again later."
        }
        if self.isSubscriptionNoticeOnly(text: text) {
            return text.localizedCaseInsensitiveContains(self.usageInsightsMarker)
                ? "Claude CLI /usage returned usage insights without quota data."
                : self.subscriptionQuotaUnavailableDescription
        }
        if lower.contains("failed to load usage data") {
            return "Claude CLI could not load usage data. Open the CLI and retry `/usage`."
        }
        if compact.contains("failedtoloadusagedata") {
            return "Claude CLI could not load usage data. Open the CLI and retry `/usage`."
        }
        return nil
    }

    private static func usageFailureLine(text: String) -> String? {
        let pattern = #"failed\s*to\s*load\s*usage\s*data[^\r\n]*"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.matches(in: text, range: range).last,
              let matchRange = Range(match.range, in: text)
        else { return nil }
        return String(text[matchRange])
    }

    private static func usageProbeError(message: String) -> ClaudeStatusProbeError {
        let lower = message.lowercased()
        let authenticationMarkers = [
            "authentication_error",
            "permission_error",
            "token_expired",
            "token expired",
            "token has expired",
            "oauth account information not found",
            "does not have access to claude code",
            "run /login",
            "run `claude login`",
            "run claude login",
            "api error: 401",
            "api error: 403",
            "forbidden",
            "invalid api key",
            "invalid_api_key",
            "invalid credential",
            "not authenticated",
            "not authorized",
            "token revoked",
            "unauthorized",
        ]
        if authenticationMarkers.contains(where: { lower.contains($0) }) {
            return .authenticationFailed(message)
        }
        return .parseFailed(message)
    }

    private static func isUsageStillLoading(text: String) -> Bool {
        let normalized = Self.cleanCapture(text).lowercased().filter { !$0.isWhitespace }
        guard normalized.contains("loadingusage") else { return false }
        return !self.usageCaptureHasQuotaValue(normalized) && self.allPercents(text).isEmpty
    }

    /// Returns true when the text contains only a subscription notice with no session/weekly quota data.
    /// CLI 2.1+ can return "You are currently using your subscription to power your Claude Code usage"
    /// which lacks the "Current session" / "Current week" labels and percentage values needed for quota display.
    /// A PTY capture may contain both an intermediate "Loading usage data…" panel and the final subscription
    /// notice; `loadingusage` is not treated as quota data in this check so mixed captures surface correctly.
    private static func isSubscriptionNoticeOnly(text: String) -> Bool {
        let normalized = text.lowercased().filter { !$0.isWhitespace }
        guard normalized.contains("currentlyusingyoursubscription"),
              normalized.contains("claudecodeusage") else { return false }
        // Only real session/week labels and actual percentage values count as quota data.
        // `loadingusage` is not quota data — a mixed loading+subscription PTY capture should
        // surface the subscription error, not a still-loading stall.
        let hasQuotaData = normalized.contains("currentsession") || normalized.contains("currentweek")
            || normalized.contains("%used") || normalized.contains("%left") || normalized.contains("%remaining")
            || normalized.contains("%available")
        return !hasQuotaData
    }

    public static func isSubscriptionQuotaUnavailableDescription(_ text: String?) -> Bool {
        text?.localizedCaseInsensitiveContains("subscription notice without session quota data") == true
    }

    /// Collect remaining percentages in the order they appear; used as a backup when labels move/rename.
    private static func allPercents(_ text: String) -> [Int] {
        let lines = text.components(separatedBy: .newlines)
        let normalized = text.lowercased().filter { !$0.isWhitespace }
        let hasUsageWindows = normalized.contains("currentsession") || normalized.contains("currentweek")
        let hasUsagePercentKeywords = normalized.contains("used") || normalized.contains("left")
            || normalized.contains("remaining") || normalized.contains("available")
        guard hasUsageWindows, hasUsagePercentKeywords else { return [] }

        // Keep this strict to avoid matching Claude's status-line context meter (e.g. "0%") as session usage when the
        // /usage panel is still rendering.
        return lines.compactMap { self.percentFromLine($0, assumeRemainingWhenUnclear: false) }
    }

    /// Ignore earlier screen fragments when a Settings/Usage navigation header is present.
    static func trimToLatestUsagePanel(_ text: String) -> String? {
        let lines = text.components(separatedBy: .newlines)
        let headers = lines.indices.filter {
            let label = self.normalizedForLabelSearch(lines[$0])
            return label.hasPrefix("settings") && label.contains("usage")
        }
        // `/status` draws the same header. Take the newest screen that is a usage panel, bounded by the next header,
        // so neither a trailing status screen nor an older quota frame can stand in for it.
        for (offset, start) in headers.enumerated().reversed() {
            let end = offset + 1 < headers.count ? headers[offset + 1] : lines.endIndex
            let panel = lines[start..<end].joined(separator: "\n")
            // Same one-edit session-label tolerance as `parse`, so a garbled newest panel is not skipped for stale
            // rows.
            let isUsagePanel = self.usageOutputLooksRelevant(panel) || lines[start..<end].contains {
                let label = self.normalizedForLabelSearch($0)
                return label.contains("nousagedata") || self.editDistance(label, "currentsession") <= 1
            }
            if isUsagePanel { return panel }
        }
        return nil
    }

    private static func extractReset(labelSubstring: String, context: LabelSearchContext) -> String? {
        // Exact match wins over a garbled duplicate, mirroring extractPercent's candidate selection.
        self.extractReset(labelSubstring: labelSubstring, context: context, allowFuzzy: false)
            ?? self.extractReset(labelSubstring: labelSubstring, context: context, allowFuzzy: true)
    }

    private static func extractReset(
        labelSubstring: String,
        context: LabelSearchContext,
        allowFuzzy: Bool) -> String?
    {
        let lines = context.lines
        let label = self.normalizedForLabelSearch(labelSubstring)
        for (idx, line) in lines.enumerated() {
            let normalizedLine = context.normalizedLines[idx]
            guard self.matchesLabel(
                line: line,
                normalizedLine: normalizedLine,
                labelSubstring: labelSubstring,
                normalizedLabel: label,
                allowFuzzy: allowFuzzy)
            else { continue }

            let window = lines.dropFirst(idx).prefix(14)
            for candidate in window {
                if self.crossesLabelBoundary(
                    line: candidate,
                    labelSubstring: labelSubstring,
                    normalizedLabel: label,
                    allowFuzzy: allowFuzzy)
                {
                    break
                }
                if let reset = self.resetFromLine(candidate) {
                    return reset
                }
            }
        }
        return nil
    }

    private static func matchesLabel(
        line: String,
        normalizedLine: String,
        labelSubstring: String,
        normalizedLabel: String,
        allowFuzzy: Bool = false) -> Bool
    {
        guard let expectedModel = self.weeklyModelName(from: labelSubstring) else {
            return normalizedLine.contains(normalizedLabel)
        }
        guard let actualModel = self.weeklyModelName(from: line) else { return false }
        let expectedNormalized = self.normalizedForLabelSearch(expectedModel)
        let actualNormalized = self.normalizedForLabelSearch(actualModel)
        // When looking up the all-models weekly bucket, tolerate garbled TUI captures ("all modls")
        // so the Weekly percent/reset are still recovered even if the clean copy never survived. The
        // fuzzy match is opt-in so callers can prefer an exact copy before accepting a corrupted one.
        if allowFuzzy, self.isAllModelsWeeklyModel(expectedNormalized) {
            return self.isAllModelsWeeklyModel(actualNormalized)
        }
        return actualNormalized == expectedNormalized
    }

    private static func crossesLabelBoundary(
        line: String,
        labelSubstring: String,
        normalizedLabel: String,
        allowFuzzy: Bool = false) -> Bool
    {
        let normalizedLine = self.normalizedForLabelSearch(line)
        guard normalizedLine.hasPrefix("current") else { return false }
        guard let expectedModel = self.weeklyModelName(from: labelSubstring) else {
            return !normalizedLine.contains(normalizedLabel)
        }
        guard let actualModel = self.weeklyModelName(from: line) else { return true }
        let expectedNormalized = self.normalizedForLabelSearch(expectedModel)
        let actualNormalized = self.normalizedForLabelSearch(actualModel)
        if allowFuzzy, self.isAllModelsWeeklyModel(expectedNormalized) {
            return !self.isAllModelsWeeklyModel(actualNormalized)
        }
        return actualNormalized != expectedNormalized
    }

    private static func weeklyModelName(from line: String) -> String? {
        self.extractFirst(pattern: #"current\s*week\s*\(([^)]+)\)"#, text: line)
    }

    /// Stable `usage.details` row ID carrying the CLI's unavailable per-model breakdown notice.
    public static let modelBreakdownDetailRowID = "claude-model-breakdown"

    static func modelBreakdownNotice(in text: String) -> String? {
        let clean = self.cleanCapture(text)
        // Preserve the diagnostic, without advertising the CLI's interactive retry shortcut.
        return self.extractFirst(
            pattern: #"(Per-model breakdown unavailable(?:[ \t]*\([^\r\n)]*\))?)"#,
            text: self.trimToLatestUsagePanel(clean) ?? clean)
    }

    /// Recognizes the "all models" weekly bucket even when the TUI capture dropped or duplicated a
    /// character (e.g. "all modls"). Claude renders `/usage` as a redrawing TUI, so the same
    /// "Current week (all models)" line can be captured mid-repaint; without tolerant matching that
    /// garbled copy escapes the all-models filter and is surfaced as a bogus second weekly row
    /// ("all modls only") beside the real Weekly limit. Genuine model-scoped names (Opus, Sonnet,
    /// Fable, …) are far outside this edit-distance window.
    private static func isAllModelsWeeklyModel(_ normalizedModel: String) -> Bool {
        normalizedModel == "allmodels" || self.editDistance(normalizedModel, "allmodels") <= 2
    }

    /// Levenshtein distance. Inputs here are short normalized model tokens, so the naive
    /// single-row implementation is more than fast enough for these quota labels.
    private static func editDistance(_ lhs: String, _ rhs: String) -> Int {
        let a = Array(lhs.unicodeScalars)
        let b = Array(rhs.unicodeScalars)
        if a.isEmpty {
            return b.count
        }
        if b.isEmpty {
            return a.count
        }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var previousDiagonal = row[0]
            row[0] = i
            for j in 1...b.count {
                let deletion = row[j] + 1
                let insertion = row[j - 1] + 1
                let substitution = previousDiagonal + (a[i - 1] == b[j - 1] ? 0 : 1)
                previousDiagonal = row[j]
                row[j] = Swift.min(deletion, insertion, substitution)
            }
        }
        return row[b.count]
    }

    private static func extractReset(labelSubstrings: [String], context: LabelSearchContext) -> String? {
        for label in labelSubstrings {
            if let value = self.extractReset(labelSubstring: label, context: context) {
                return value
            }
        }
        return nil
    }

    private static func resetFromLine(_ line: String) -> String? {
        let range = line.range(of: #"(?i)\bresets?\b"#, options: .regularExpression)
            ?? line.range(of: #"\b(?:Reset|Resets)(?=[A-Z0-9])"#, options: .regularExpression)
        guard let range else { return nil }
        let raw = String(line[range.lowerBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return self.cleanResetLine(raw)
    }

    private static func normalizedForLabelSearch(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains))
    }

    private static func cleanResetLine(_ raw: String) -> String {
        // TTY capture sometimes appends a stray ")" at line ends; trim it to keep snapshots stable.
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: " )"))
        cleaned = cleaned.replacingOccurrences(
            of: #"(?i)\b([A-Za-z]{3}\s+\d{1,2})\s+t\s+(\d)"#,
            with: "$1 at $2",
            options: .regularExpression)
        let openCount = cleaned.count(where: { $0 == "(" })
        let closeCount = cleaned.count(where: { $0 == ")" })
        if openCount > closeCount {
            cleaned.append(")")
        }
        return cleaned
    }

    /// Parses explicit-year resets at their stated occurrence; recurring forms resolve forward in any explicit
    /// timezone.
    public static func parseResetDate(from text: String?, now: Date = .init()) -> Date? {
        self.parseResetDate(from: text, now: now, expectedWindow: nil)
    }

    /// Quota surfaces may accept a recently stale occurrence when the next occurrence cannot belong to that window.
    package static func parseResetDate(
        from text: String?,
        now: Date = .init(),
        expectedWindow: TimeInterval?) -> Date?
    {
        guard let normalized = self.normalizeResetInput(text) else { return nil }
        let (raw, timeZone) = normalized

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone ?? TimeZone.current
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = formatter.timeZone
        // Parse yearless Feb 29 independently of the current year, then resolve validated calendar occurrences.
        formatter.defaultDate = calendar.date(from: DateComponents(year: 2000, month: 1, day: 1))

        if let date = self.parseDate(raw, formats: Self.resetDateTimeWithExplicitYear, formatter: formatter) {
            return self.resolveOccurrence(
                self.explicitOccurrences(for: date, calendar: calendar),
                now: now,
                expectedWindow: expectedWindow)
        }
        if let date = self.parseDate(raw, formats: Self.resetDateTimeWithMinutes, formatter: formatter) {
            let comps = calendar.dateComponents([.month, .day, .hour, .minute], from: date)
            return self.resolveOccurrence(
                self.yearlyOccurrences(for: comps, now: now, calendar: calendar),
                now: now,
                expectedWindow: expectedWindow)
        }
        if let date = self.parseDate(raw, formats: Self.resetDateTimeHourOnly, formatter: formatter) {
            let comps = calendar.dateComponents([.month, .day, .hour], from: date)
            return self.resolveOccurrence(
                self.yearlyOccurrences(for: comps, now: now, calendar: calendar),
                now: now,
                expectedWindow: expectedWindow)
        }

        if let time = self.parseDate(raw, formats: Self.resetTimeWithMinutes, formatter: formatter) {
            let comps = calendar.dateComponents([.hour, .minute], from: time)
            return self.resolveOccurrence(
                self.dailyOccurrences(for: comps, now: now, calendar: calendar),
                now: now,
                expectedWindow: expectedWindow)
        }

        guard let time = self.parseDate(raw, formats: Self.resetTimeHourOnly, formatter: formatter) else { return nil }
        let comps = calendar.dateComponents([.hour], from: time)
        return self.resolveOccurrence(
            self.dailyOccurrences(for: comps, now: now, calendar: calendar),
            now: now,
            expectedWindow: expectedWindow)
    }

    private static func explicitOccurrences(for date: Date, calendar: Calendar) -> [Date] {
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        guard let year = components.year,
              let month = components.month,
              let day = components.day,
              let hour = components.hour,
              let minute = components.minute
        else { return [] }
        return self.exactLocalOccurrences(
            DateComponents(
                timeZone: calendar.timeZone,
                year: year,
                month: month,
                day: day,
                hour: hour,
                minute: minute,
                second: 0),
            calendar: calendar)
    }

    private static func resolveOccurrence(
        _ candidates: [Date],
        now: Date,
        expectedWindow: TimeInterval?) -> Date?
    {
        let sortedCandidates = candidates.sorted()
        guard let future = sortedCandidates.first(where: { $0 >= now }) else { return sortedCandidates.last }
        guard let expectedWindow else { return future }

        let horizon = max(0, expectedWindow)
        let past = sortedCandidates.last(where: { $0 < now })
        let pastIsPlausible = past.map { now.timeIntervalSince($0) <= horizon } ?? false
        let futureIsPlausible = future.timeIntervalSince(now) <= horizon
        return pastIsPlausible && !futureIsPlausible ? past : future
    }

    private static func yearlyOccurrences(
        for components: DateComponents,
        now: Date,
        calendar: Calendar) -> [Date]
    {
        guard let month = components.month,
              let day = components.day,
              let hour = components.hour
        else { return [] }
        let currentYear = calendar.component(.year, from: now)
        // Eight years covers the Gregorian century gap between leap days (for example, 2096 to 2104).
        return ((currentYear - 8)...(currentYear + 8)).flatMap { year in
            self.exactLocalOccurrences(
                DateComponents(
                    timeZone: calendar.timeZone,
                    year: year,
                    month: month,
                    day: day,
                    hour: hour,
                    minute: components.minute ?? 0,
                    second: 0),
                calendar: calendar)
        }
    }

    private static func dailyOccurrences(
        for components: DateComponents,
        now: Date,
        calendar: Calendar) -> [Date]
    {
        guard let hour = components.hour else { return [] }
        let startOfToday = calendar.startOfDay(for: now)
        return (-1...1).flatMap { offset -> [Date] in
            guard let day = calendar.date(byAdding: .day, value: offset, to: startOfToday) else { return [] }
            let dayComponents = calendar.dateComponents([.year, .month, .day], from: day)
            guard let year = dayComponents.year,
                  let month = dayComponents.month,
                  let dayOfMonth = dayComponents.day
            else { return [] }
            return self.exactLocalOccurrences(
                DateComponents(
                    timeZone: calendar.timeZone,
                    year: year,
                    month: month,
                    day: dayOfMonth,
                    hour: hour,
                    minute: components.minute ?? 0,
                    second: 0),
                calendar: calendar)
        }
    }

    /// Returns both instants when a local wall time repeats during a daylight-saving transition.
    private static func exactLocalOccurrences(
        _ target: DateComponents,
        calendar: Calendar) -> [Date]
    {
        guard let year = target.year,
              let month = target.month,
              let day = target.day,
              let hour = target.hour,
              let minute = target.minute,
              let firstApproximation = calendar.date(from: target) else { return [] }
        let approximationComponents = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: firstApproximation)
        guard approximationComponents.year == year,
              approximationComponents.month == month,
              approximationComponents.day == day,
              approximationComponents.hour == hour,
              approximationComponents.minute == minute,
              approximationComponents.second == 0
        else { return [] }
        let startOfDay = calendar.startOfDay(for: firstApproximation)
        guard let searchStart = calendar.date(byAdding: .second, value: -1, to: startOfDay) else { return [] }

        var results: [Date] = []
        for policy in [Calendar.RepeatedTimePolicy.first, .last] {
            guard let date = calendar.nextDate(
                after: searchStart,
                matching: target,
                matchingPolicy: .strict,
                repeatedTimePolicy: policy,
                direction: .forward)
            else { continue }
            let resolved = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            guard resolved.year == year,
                  resolved.month == month,
                  resolved.day == day,
                  resolved.hour == hour,
                  resolved.minute == minute,
                  resolved.second == 0,
                  !results.contains(date)
            else { continue }
            results.append(date)
        }
        return results
    }

    private static let resetTimeWithMinutes = ["h:mma", "h:mm a", "HH:mm", "H:mm"]
    private static let resetTimeHourOnly = ["ha", "h a"]

    private static let resetDateTimeWithExplicitYear = [
        "MMM d, yyyy, h:mma",
        "MMM d, yyyy, h:mm a",
        "MMM d, yyyy, HH:mm",
        "MMM d, yyyy h:mma",
        "MMM d, yyyy h:mm a",
        "MMM d, yyyy HH:mm",
        "MMM d yyyy h:mma",
        "MMM d yyyy h:mm a",
        "MMM d yyyy HH:mm",
        "MMM d, yyyy, ha",
        "MMM d, yyyy, h a",
        "MMM d, yyyy, HH",
        "MMM d, yyyy ha",
        "MMM d, yyyy h a",
        "MMM d, yyyy HH",
        "MMM d yyyy ha",
        "MMM d yyyy h a",
        "MMM d yyyy HH",
    ]

    private static let resetDateTimeWithMinutes = [
        "MMM d, h:mma",
        "MMM d, h:mm a",
        "MMM d h:mma",
        "MMM d h:mm a",
        "MMM d, HH:mm",
        "MMM d HH:mm",
    ]

    private static let resetDateTimeHourOnly = [
        "MMM d, ha",
        "MMM d, h a",
        "MMM d ha",
        "MMM d h a",
    ]

    private static func normalizeResetInput(_ text: String?) -> (String, TimeZone?)? {
        guard var raw = text?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        raw = raw.replacingOccurrences(of: #"(?i)^resets?:?\s*"#, with: "", options: .regularExpression)
        // Newer CLIs append window progress after the reset ("· day 1 of 7", "· 31m of 5h").
        if let separator = raw.range(of: "·") {
            raw = String(raw[..<separator.lowerBound])
        }
        raw = raw.replacingOccurrences(of: " at ", with: " ", options: .caseInsensitive)
        raw = raw.replacingOccurrences(of: #"(?i)\b([A-Za-z]{3})(\d)"#, with: "$1 $2", options: .regularExpression)
        raw = raw.replacingOccurrences(of: #",(\d)"#, with: ", $1", options: .regularExpression)
        raw = raw.replacingOccurrences(of: #"(?i)(\d)at(?=\d)"#, with: "$1 ", options: .regularExpression)
        raw = raw.replacingOccurrences(
            of: #"(?<=\d)\.(\d{2})\b"#,
            with: ":$1",
            options: .regularExpression)

        let timeZone = self.extractTimeZone(from: &raw)
        raw = raw.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? nil : (raw, timeZone)
    }

    private static func extractTimeZone(from text: inout String) -> TimeZone? {
        guard let tzRange = text.range(of: #"\(([^)]+)\)"#, options: .regularExpression) else { return nil }
        let tzID = String(text[tzRange]).trimmingCharacters(in: CharacterSet(charactersIn: "() "))
        text.removeSubrange(tzRange)
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return TimeZone(identifier: tzID)
    }

    private static func parseDate(_ text: String, formats: [String], formatter: DateFormatter) -> Date? {
        for pattern in formats {
            formatter.dateFormat = pattern
            if let date = formatter.date(from: text) {
                return date
            }
        }
        return nil
    }

    /// Extract login/plan string from CLI output.
    private static func extractLoginMethod(text: String) -> String? {
        guard !text.isEmpty else { return nil }
        if let explicit = self.extractFirst(pattern: #"(?i)login\s+method:\s*(.+)"#, text: text) {
            return ClaudePlan.cliCompatibilityLoginMethod(UsageFormatter.cleanPlanName(explicit))
        }
        // Capture any "Claude <...>" phrase (e.g., Max/Pro/Ultra/Team) to avoid future plan-name churn.
        // Strip any leading ANSI that may have survived (rare) before matching.
        // Use horizontal whitespace ([ \t]) rather than \s so the match stays on a single rendered line:
        // \s spans newlines, which let "…use Claude" bridge into the /usage panel's "d → today" hint and
        // produced a bogus "Dtoday" plan label after ANSI stripping glued the lines together.
        let planPattern = #"(?i)(claude[ \t]+[a-z0-9][a-z0-9 \t._-]{0,24})"#
        var candidates: [String] = []
        if let regex = try? NSRegularExpression(pattern: planPattern, options: []) {
            let nsrange = NSRange(text.startIndex..<text.endIndex, in: text)
            regex.enumerateMatches(in: text, options: [], range: nsrange) { match, _, _ in
                guard let match,
                      match.numberOfRanges >= 2,
                      let r = Range(match.range(at: 1), in: text) else { return }
                let cleaned = UsageFormatter.cleanPlanName(String(text[r]))
                candidates.append(ClaudePlan.cliCompatibilityLoginMethod(cleaned) ?? cleaned)
            }
        }
        if let plan = candidates.first(where: { cand in
            let lower = cand.lowercased()
            return !lower.contains("code v") && !lower.contains("code version") && !lower.contains("code")
        }) {
            return plan
        }
        return nil
    }

    private static func dumpIfNeeded(enabled: Bool, reason: String, usage: String, status: String?) {
        guard enabled else { return }
        let stamp = ISO8601DateFormatter().string(from: Date())
        var parts = [
            "=== Claude parse dump @ \(stamp) ===",
            "Reason: \(reason)",
            "",
            "--- usage (clean) ---",
            usage,
            "",
        ]
        if let status {
            parts.append(contentsOf: [
                "--- status (raw/optional) ---",
                status,
                "",
            ])
        }
        let body = parts.joined(separator: "\n")
        Task { @MainActor in self.recordDump(body) }
    }

    // MARK: - Dump storage (in-memory ring buffer)

    @MainActor private static var recentDumps: [String] = []

    @MainActor private static func recordDump(_ text: String) {
        if self.recentDumps.count >= 5 {
            self.recentDumps.removeFirst()
        }
        self.recentDumps.append(text)
    }

    public static func latestDumps() async -> String {
        await MainActor.run {
            let result = Self.recentDumps.joined(separator: "\n\n---\n\n")
            return result.isEmpty ? "No Claude parse dumps captured yet." : result
        }
    }

    #if DEBUG
    public static func _replaceDumpsForTesting(_ dumps: [String]) async {
        await MainActor.run {
            self.recentDumps = dumps
        }
    }
    #endif

    private static func extractUsageErrorJSON(text: String) -> String? {
        let pattern = #"Failed\s*to\s*load\s*usage\s*data:\s*(\{.*\})"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges >= 2,
              let jsonRange = Range(match.range(at: 1), in: text)
        else {
            return nil
        }

        let jsonString = String(text[jsonRange])
        let compactJSON = jsonString.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
        let data = (compactJSON.isEmpty ? jsonString : compactJSON).data(using: .utf8)
        guard let data,
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = payload["error"] as? [String: Any]
        else {
            return nil
        }

        let message = (error["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let details = error["details"] as? [String: Any]
        let code = (details?["error_code"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let type = (error["type"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if type == "rate_limit_error" {
            return "Claude CLI usage endpoint is rate limited right now. Please try again later."
        }

        var parts: [String] = []
        if let message, !message.isEmpty {
            parts.append(message)
        }
        if let code, !code.isEmpty {
            parts.append("(\(code))")
        }

        guard !parts.isEmpty else { return nil }
        let hint = parts.joined(separator: " ")

        if let code, code.lowercased().contains("token") {
            return "\(hint). Run `claude login` to refresh."
        }
        if type == "authentication_error" || type == "permission_error" {
            return "Claude CLI authentication error: \(hint). Run `claude login`."
        }
        return "Claude CLI error: \(hint)"
    }

    // MARK: - Process helpers

    private static func resolvedBinaryPath(
        binaryName: String,
        environment: [String: String] = ProcessInfo.processInfo.environment) -> String?
    {
        if binaryName.contains("/") {
            return binaryName
        }
        return ClaudeCLIResolver.resolvedBinaryPath(environment: environment)
    }

    private static func isBinaryAvailable(_ binaryPathOrName: String?) -> Bool {
        guard let binaryPathOrName else { return false }
        return FileManager.default.isExecutableFile(atPath: binaryPathOrName)
            || TTYCommandRunner.which(binaryPathOrName) != nil
    }

    static func probeWorkingDirectoryURL() -> URL {
        let fm = FileManager.default
        let dir = self.dedicatedProbeWorkingDirectoryURL()
        guard self.isDedicatedProbeWorkingDirectory(dir) else { return fm.temporaryDirectory }
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        } catch {
            return fm.temporaryDirectory
        }
    }

    /// CodexBar's own probe directory. `probeWorkingDirectoryURL()` falls back to the shared temporary directory when
    /// it cannot be created; only this directory may have Claude's workspace trust accepted on the user's behalf.
    static func dedicatedProbeWorkingDirectoryURL() -> URL {
        #if DEBUG
        if let override = self.dedicatedProbeDirectoryOverrideForTesting {
            return override
        }
        #endif
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        return base
            .appendingPathComponent("CodexBar", isDirectory: true)
            .appendingPathComponent("ClaudeProbe", isDirectory: true)
    }

    static func isDedicatedProbeWorkingDirectory(_ directory: URL) -> Bool {
        let expected = self.dedicatedProbeWorkingDirectoryURL().standardizedFileURL
        let parent = expected.deletingLastPathComponent()
        let unredirected = parent.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(parent.lastPathComponent, isDirectory: true)
            .appendingPathComponent(expected.lastPathComponent, isDirectory: true)
        return directory.standardizedFileURL.path == expected.path
            && expected.resolvingSymlinksInPath().path == unredirected.path
    }

    static func preparedProbeWorkingDirectoryURL() -> URL {
        let directory = self.probeWorkingDirectoryURL()
        guard self.isDedicatedProbeWorkingDirectory(directory) else { return directory }
        do {
            try self.prepareProbeWorkingDirectory(at: directory)
        } catch {
            Self.log.warning(
                "Claude probe local settings unavailable",
                metadata: ["error": error.localizedDescription])
        }
        return directory
    }

    static func prepareProbeWorkingDirectory(at directory: URL, fileManager fm: FileManager = .default) throws {
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let claudeDirectory = directory.appendingPathComponent(".claude", isDirectory: true)
        try fm.createDirectory(at: claudeDirectory, withIntermediateDirectories: true)

        let settingsURL = claudeDirectory.appendingPathComponent("settings.local.json")
        var settings = (try? self.readSettingsObject(from: settingsURL, fileManager: fm)) ?? [:]
        settings["disableDeepLinkRegistration"] = "disable"
        let data = try JSONSerialization.data(
            withJSONObject: settings,
            options: [.prettyPrinted, .sortedKeys])
        try data.write(to: settingsURL, options: .atomic)
    }

    private static func readSettingsObject(from url: URL, fileManager fm: FileManager) throws -> [String: Any] {
        guard fm.fileExists(atPath: url.path) else {
            return [:]
        }
        let data = try Data(contentsOf: url)
        guard !data.isEmpty else {
            return [:]
        }
        let object = try JSONSerialization.jsonObject(with: data)
        return object as? [String: Any] ?? [:]
    }

    /// Run claude CLI inside a PTY so we can respond to interactive permission prompts.
    private static func capture(
        subcommand: String,
        binary: String,
        accountScope: String,
        timeout: TimeInterval,
        environment: [String: String]) async throws -> String
    {
        let stopOnSubstrings = subcommand == "/usage" ? ["Failed to load usage data"] : []
        let idleTimeout: TimeInterval? = subcommand == "/usage" ? nil : 3.0
        let sendEnterEvery: TimeInterval? = subcommand == "/usage" ? 0.8 : nil
        let stopWhenNormalized: (@Sendable (String) -> Bool)? = subcommand == "/usage"
            ? { @Sendable normalizedScan in
                Self.usageCaptureIsComplete(normalizedScan)
                    || Self.usageCaptureHasSubscriptionNotice(normalizedScan)
            }
            : nil
        do {
            return try await ClaudeCLISession.current.capture(
                subcommand: subcommand,
                binary: binary,
                accountScope: accountScope,
                timeout: timeout,
                environment: environment,
                idleTimeout: idleTimeout,
                stopOnSubstrings: stopOnSubstrings,
                stopWhenNormalized: stopWhenNormalized,
                settleAfterStop: subcommand == "/usage" ? 2.0 : 0.25,
                sendEnterEvery: sendEnterEvery)
        } catch ClaudeCLISession.SessionError.processExited, ClaudeCLISession.SessionError.timedOut {
            await ClaudeCLISession.current.reset()
            throw ClaudeStatusProbeError.timedOut
        } catch ClaudeCLISession.SessionError.launchFailed(_) {
            throw ClaudeStatusProbeError.claudeNotInstalled
        } catch {
            await ClaudeCLISession.current.reset()
            throw error
        }
    }

    static func usageCaptureIsComplete(_ normalizedText: String) -> Bool {
        // The CLI can show session quotas while its scoped weekly rows are still refreshing.
        !normalizedText.contains("refreshing…esctocancel")
            && !normalizedText.contains("refreshing...esctocancel")
            && self.usageCaptureHasQuotaValue(normalizedText)
    }

    /// Plans without a five-hour session window start the quota rows at the weekly limit.
    static func usageCaptureHasQuotaValue(_ normalizedText: String) -> Bool {
        let insightsStart = normalizedText.range(of: "what'scontributingtoyourlimitsusage?")?.lowerBound
            ?? normalizedText.endIndex
        let quotaText = normalizedText[..<insightsStart]
        let quotaLabel = quotaText.range(of: "currentsession") ?? quotaText.range(of: "currentweek")
        let tail = quotaLabel.map { quotaText[$0.upperBound...] }
            ?? normalizedText.range(of: "usagecredits", options: .backwards).map { normalizedText[$0.upperBound...] }
        return tail?.range(of: #"[0-9]{1,3}(?:\.[0-9]+)?%"#, options: .regularExpression) != nil
    }

    private static func usageCaptureHasSubscriptionNotice(_ normalizedText: String) -> Bool {
        normalizedText.contains("currentlyusingyoursubscription")
            && normalizedText.contains("claudecodeusage")
    }
}
