import Foundation

struct AntigravityCLIReportFetchStrategy: ProviderFetchStrategy {
    enum Command {
        case usage
        case printUsage

        var arguments: [String] {
            switch self {
            case .usage: ["usage", "--json"]
            case .printUsage: ["-p", "/usage", "--output-format", "json", "--print-timeout", "90s"]
            }
        }
    }

    static let firstUsageVersion: (UInt, UInt, UInt) = (1, 5, 22)
    let command: Command
    var deadline = ProcessInfo.processInfo.systemUptime + 90
    var id: String {
        self.command == .usage ? "antigravity.cli-report" : "antigravity.cli-print-report"
    }

    let kind = ProviderFetchKind.cli

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        guard self.command == .usage else { return true }
        guard let binary = BinaryLocator.resolveAntigravityBinary(env: context.env),
              let version = try? await AntigravityCLIHTTPSFetchStrategy.agyVersion(
                  binary: binary,
                  environment: context.env)
        else { return false }
        return version >= Self.firstUsageVersion
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        guard let binary = BinaryLocator.resolveAntigravityBinary(env: context.env) else {
            throw AntigravityStatusProbeError.cliReportFailed(.executableNotFound)
        }
        let remaining = self.deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0 else { throw AntigravityStatusProbeError.timedOut }
        let usage = try await AntigravityCLIHTTPSFetchStrategy.fetchReportSnapshot(
            binary: binary, environment: context.env, timeout: remaining, command: self.command)
        return self.makeResult(usage: usage, sourceLabel: AntigravityUsageDataSource.officialCLI.sourceLabel)
    }

    func shouldFallback(on error: Error, context _: ProviderFetchContext) -> Bool {
        self.command == .usage && !(error is CancellationError)
    }
}
