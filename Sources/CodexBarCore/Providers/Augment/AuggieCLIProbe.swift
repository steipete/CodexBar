import Foundation

#if os(macOS)

/// Fetches Augment usage via `auggie account status` CLI command
public struct AuggieCLIProbe: Sendable {
    private static let log = CodexBarLog.logger(LogCategories.auggieCLI)

    public init() {}

    public func fetch() async throws -> AugmentStatusSnapshot {
        let env = ProcessInfo.processInfo.environment
        let loginPATH = LoginShellPathCache.shared.current
        let executable = BinaryLocator.resolveAuggieBinary(env: env, loginPATH: loginPATH) ?? "auggie"

        var pathEnv = env
        pathEnv["PATH"] = PathBuilder.effectivePATH(
            purposes: [.tty, .nodeTooling],
            env: env,
            loginPATH: loginPATH)

        let result = try await SubprocessRunner.run(
            binary: executable,
            arguments: ["account", "status"],
            environment: pathEnv,
            timeout: 15,
            label: "auggie-account-status")

        let output = result.stdout

        guard !output.isEmpty else {
            if !result.stderr.isEmpty {
                Self.log.error("Auggie stderr: \(result.stderr)")
            }
            throw AuggieCLIError.noOutput
        }

        // Check for auth errors
        if output.contains("Authentication failed") || output.contains("auggie login") {
            throw AuggieCLIError.notAuthenticated
        }

        return try self.parse(output)
    }

    func parse(_ output: String) throws -> AugmentStatusSnapshot {
        // Legacy output:
        // Max Plan 450,000 credits / month
        // 11,657 remaining · 953,170 / 964,827 credits used
        // 2 days remaining in this billing cycle (ends 1/8/2026)
        //
        // Current output (2026+):
        // 319,054 credits remaining                     Max Plan
        // 450,000 credits / month
        // 9 days remaining in this billing cycle (ends 6/9/2026)

        var maxCredits: Int?
        var remaining: Int?
        var used: Int?
        var total: Int?
        var billingCycleEnd: Date?

        for line in output.split(separator: "\n").map(String.init) {
            func credits(_ pattern: String) -> Int? {
                TextParsing.firstCapture(pattern: pattern, text: line)
                    .flatMap { Int($0.replacingOccurrences(of: ",", with: "")) }
            }

            if line.contains("credits / month") {
                maxCredits = credits(#"([\d,]+)\s+credits\s*/\s*month"#) ?? maxCredits
                total = total ?? maxCredits
            } else if line.contains("Max Plan"), !line.contains("remaining") {
                maxCredits = credits(#"([\d,]+)\s+credits"#) ?? maxCredits
            }
            if !line.contains("billing cycle") {
                remaining = credits(#"([\d,]+)\s+credits\s+remaining"#) ?? remaining
            }
            if line.contains("remaining"), line.contains("credits used") {
                remaining = credits(#"([\d,]+)\s+remaining"#) ?? remaining
                used = credits(#"([\d,]+)\s*/\s*[\d,]+\s+credits used"#) ?? used
                total = credits(#"[\d,]+\s*/\s*([\d,]+)\s+credits used"#) ?? total
            }
            if line.contains("billing cycle"),
               let end = TextParsing.firstCapture(pattern: #"ends\s+([\d/]+)"#, text: line)
            {
                let formatter = DateFormatter()
                formatter.dateFormat = "M/d/yyyy"
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = TimeZone.current
                billingCycleEnd = formatter.date(from: end)
            }
        }

        guard let finalRemaining = remaining, let finalTotal = total ?? maxCredits else {
            Self.log.error("Failed to parse auggie output: \(output)")
            throw AuggieCLIError.parseError("Could not extract credits from output")
        }

        let finalUsed = used ?? max(0, finalTotal - finalRemaining)

        return AugmentStatusSnapshot(
            creditsRemaining: Double(finalRemaining),
            creditsUsed: Double(finalUsed),
            creditsLimit: Double(finalTotal),
            billingCycleEnd: billingCycleEnd,
            accountEmail: nil,
            accountPlan: maxCredits.map { "\($0.formatted()) credits/month" },
            rawJSON: nil)
    }
}

#else

public struct AuggieCLIProbe: Sendable {
    public init() {}

    public func fetch() async throws -> AugmentStatusSnapshot {
        throw AugmentStatusProbeError.notSupported
    }
}

#endif

public enum AuggieCLIError: LocalizedError {
    case noOutput
    case notAuthenticated
    case parseError(String)

    public var errorDescription: String? {
        switch self {
        case .noOutput:
            "Auggie CLI returned no output"
        case .notAuthenticated:
            "Not authenticated. Run 'auggie login' to authenticate."
        case let .parseError(msg):
            "Failed to parse auggie output: \(msg)"
        }
    }
}
