import Foundation

public struct ClaudeSourcePlanningInput: Equatable, Sendable {
    public let runtime: ProviderRuntime
    public let selectedDataSource: ClaudeUsageDataSource
    public let webExtrasEnabled: Bool
    public let hasWebSession: Bool
    public let hasCLI: Bool
    public let hasOAuthCredentials: Bool

    public init(
        runtime: ProviderRuntime,
        selectedDataSource: ClaudeUsageDataSource,
        webExtrasEnabled: Bool,
        hasWebSession: Bool,
        hasCLI: Bool,
        hasOAuthCredentials: Bool)
    {
        self.runtime = runtime
        self.selectedDataSource = selectedDataSource
        self.webExtrasEnabled = webExtrasEnabled
        self.hasWebSession = hasWebSession
        self.hasCLI = hasCLI
        self.hasOAuthCredentials = hasOAuthCredentials
    }
}

public enum ClaudeSourcePlanReason: String, Equatable, Sendable {
    case explicitSourceSelection = "explicit-source-selection"
    case explicitOAuthOwnerCLIFallback = "explicit-oauth-owner-cli-fallback"
    case appAutoPreferredOAuth = "app-auto-preferred-oauth"
    case appAutoFallbackCLI = "app-auto-fallback-cli"
    case appAutoFallbackWeb = "app-auto-fallback-web"
    case cliAutoPreferredWeb = "cli-auto-preferred-web"
    case cliAutoFallbackOAuth = "cli-auto-fallback-oauth"
    case cliAutoFallbackCLI = "cli-auto-fallback-cli"
}

public struct ClaudeFetchPlanStep: Equatable, Sendable {
    public let dataSource: ClaudeUsageDataSource
    public let inclusionReason: ClaudeSourcePlanReason
    public let isPlausiblyAvailable: Bool

    public init(
        dataSource: ClaudeUsageDataSource,
        inclusionReason: ClaudeSourcePlanReason,
        isPlausiblyAvailable: Bool)
    {
        self.dataSource = dataSource
        self.inclusionReason = inclusionReason
        self.isPlausiblyAvailable = isPlausiblyAvailable
    }
}

public struct ClaudeFetchPlan: Equatable, Sendable {
    public let input: ClaudeSourcePlanningInput
    public let orderedSteps: [ClaudeFetchPlanStep]

    public init(input: ClaudeSourcePlanningInput, orderedSteps: [ClaudeFetchPlanStep]) {
        self.input = input
        self.orderedSteps = orderedSteps
    }

    public var availableSteps: [ClaudeFetchPlanStep] {
        self.orderedSteps.filter(\.isPlausiblyAvailable)
    }

    public var isNoSourceAvailable: Bool {
        !self.orderedSteps.contains(where: \.isPlausiblyAvailable)
    }

    public var preferredStep: ClaudeFetchPlanStep? {
        if self.input.selectedDataSource == .auto ||
            (self.input.selectedDataSource == .oauth && self.input.runtime == .app)
        {
            return self.orderedSteps.first(where: \.isPlausiblyAvailable)
        }
        return self.orderedSteps.first
    }

    public var executionSteps: [ClaudeFetchPlanStep] {
        self.input.selectedDataSource == .auto ? self.availableSteps : self.orderedSteps
    }

    public var compatibilityStrategy: ClaudeUsageStrategy? {
        guard let preferredStep else { return nil }
        let useWebExtras = self.input.runtime == .app
            && preferredStep.dataSource == .cli
            && self.input.webExtrasEnabled
        return ClaudeUsageStrategy(
            dataSource: preferredStep.dataSource,
            useWebExtras: useWebExtras)
    }

    public var orderLabel: String {
        self.orderedSteps.map(\.dataSource.sourceLabel).joined(separator: "→")
    }

    public func debugLines() -> [String] {
        var lines = ["planner_order=\(self.orderLabel)"]
        lines.append("planner_selected=\(self.preferredStep?.dataSource.rawValue ?? "none")")
        lines.append("planner_no_source=\(self.isNoSourceAvailable)")
        for step in self.orderedSteps {
            let availability = step.isPlausiblyAvailable ? "available" : "unavailable"
            lines.append(
                "planner_step.\(step.dataSource.rawValue)=\(availability) reason=\(step.inclusionReason.rawValue)")
        }
        return lines
    }
}

public enum ClaudeCLIResolver {
    #if DEBUG
    @TaskLocal static var resolvedBinaryPathOverrideForTesting: String?

    public static var currentResolvedBinaryPathOverrideForTesting: String? {
        self.resolvedBinaryPathOverrideForTesting
    }

    public static func withResolvedBinaryPathOverrideForTesting<T>(
        _ path: String?,
        operation: () async throws -> T) async rethrows -> T
    {
        try await self.$resolvedBinaryPathOverrideForTesting.withValue(path) {
            try await operation()
        }
    }
    #endif

    public static func resolvedBinaryPath(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        loginPATH: [String]? = LoginShellPathCache.shared.current)
        -> String?
    {
        #if DEBUG
        if let override = self.resolvedBinaryPathOverrideForTesting {
            return FileManager.default.isExecutableFile(atPath: override) ? override : nil
        }
        #endif

        var normalizedEnvironment = environment
        if let override = environment["CLAUDE_CLI_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines) {
            if override.isEmpty {
                normalizedEnvironment.removeValue(forKey: "CLAUDE_CLI_PATH")
            } else {
                normalizedEnvironment["CLAUDE_CLI_PATH"] = override
                if FileManager.default.isExecutableFile(atPath: override) {
                    return override
                }
            }
        }

        return BinaryLocator.resolveClaudeBinary(
            env: normalizedEnvironment,
            loginPATH: loginPATH)
    }

    public static func isAvailable(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        self.resolvedBinaryPath(environment: environment) != nil
    }
}

public enum ClaudeSourcePlanner {
    public static func resolve(input: ClaudeSourcePlanningInput) -> ClaudeFetchPlan {
        func step(_ source: ClaudeUsageDataSource, _ reason: ClaudeSourcePlanReason) -> ClaudeFetchPlanStep {
            let available = switch source {
            case .auto, .api: false
            case .oauth: input.hasOAuthCredentials
            case .web: input.hasWebSession
            case .cli: input.hasCLI
            }
            return ClaudeFetchPlanStep(dataSource: source, inclusionReason: reason, isPlausiblyAvailable: available)
        }

        var steps: [ClaudeFetchPlanStep]
        switch (input.selectedDataSource, input.runtime) {
        case (.auto, .app):
            steps = [
                step(.oauth, .appAutoPreferredOAuth),
                step(.cli, .appAutoFallbackCLI),
                step(.web, .appAutoFallbackWeb),
            ]
        case (.auto, .cli):
            steps = [step(.web, .cliAutoPreferredWeb)]
            // Only Linux CLI Auto plans an OAuth attempt.
            if input.hasOAuthCredentials { steps.append(step(.oauth, .cliAutoFallbackOAuth)) }
            steps.append(step(.cli, .cliAutoFallbackCLI))
        case (.oauth, .app):
            steps = [step(.oauth, .explicitSourceSelection), step(.cli, .explicitOAuthOwnerCLIFallback)]
        case (.api, _), (.web, _), (.cli, _), (.oauth, .cli):
            steps = [step(input.selectedDataSource, .explicitSourceSelection)]
        }
        return ClaudeFetchPlan(input: input, orderedSteps: steps)
    }
}
