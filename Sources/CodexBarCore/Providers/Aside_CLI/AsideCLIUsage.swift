import Foundation

enum AsideCLIError: LocalizedError, Equatable {
    case disabled
    case unsupported
    case signedOut
    case failed
    case malformed

    var errorDescription: String? {
        switch self {
        case .disabled: "Keychain access is disabled. The Aside CLI may need it to read your login."
        case .unsupported: "Update the Aside CLI to a version with the usage command."
        case .signedOut: "Run `aside login` or sign in to Aside Browser, then refresh."
        case .failed: "Aside usage failed. Check your login with `aside usage`."
        case .malformed: "Aside returned invalid weekly usage. Check your Aside CLI version."
        }
    }
}

enum AsideCLIUsage {
    static let creditTitle = "Credits"

    static func fetch(binary: String, environment: [String: String]) async throws -> UsageSnapshot {
        let allowed: Set = [
            "HOME", "PATH", "USER", "TMPDIR", "LANG", "LC_ALL", "XDG_CONFIG_HOME", "XDG_DATA_HOME",
            "HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY", "NO_PROXY", "https_proxy", "http_proxy", "all_proxy", "no_proxy",
        ]
        let env = environment.filter { allowed.contains($0.key) }
        func run(_ arguments: [String], timeout: TimeInterval) async throws -> String {
            do {
                let data = try await CLIUsageCommand.run(
                    binary: binary,
                    arguments: arguments,
                    environment: env,
                    label: "aside",
                    timeout: timeout)
                guard let output = String(data: data, encoding: .utf8) else { throw AsideCLIError.malformed }
                return output
            } catch let SubprocessRunnerError.nonZeroExit(_, stderr) {
                // The CLI can include account details in its diagnostics.
                if stderr.contains("Sign in first: run 'aside login'") ||
                    stderr.localizedCaseInsensitiveContains("session expired") ||
                    stderr.localizedCaseInsensitiveContains("token expired") ||
                    CLIUsageCommand.requiresSignIn(stderr)
                {
                    throw AsideCLIError.signedOut
                }
                throw AsideCLIError.failed
            }
        }

        // Aside also accepts free-form prompts. Never send "usage" to a CLI that doesn't list it.
        let help = try await run(["--help"], timeout: 5)
        guard help.split(whereSeparator: \.isNewline).contains(where: { line in
            line.first?.isWhitespace == true && line.drop(while: \.isWhitespace).hasPrefix("usage [options]")
        }) else { throw AsideCLIError.unsupported }
        try Task.checkCancellation()
        let output = try await run(["usage", "--json"], timeout: 10)
        return try self.parse(output)
    }

    private struct Response: Decodable {
        struct Plan: Decodable {
            let name: String?
        }

        struct Weekly: Decodable {
            let usedPercent: Double
            let remainingPercent: Double
            let resetsAt: String
        }

        let plan: Plan?
        let weekly: Weekly
        let addOnCredits: Double?
    }

    static func parse(_ output: String) throws -> UsageSnapshot {
        guard let response = try? JSONDecoder().decode(Response.self, from: Data(output.utf8)),
              (0...100).contains(response.weekly.usedPercent),
              (0...100).contains(response.weekly.remainingPercent),
              abs(response.weekly.usedPercent + response.weekly.remainingPercent - 100) < 0.01,
              let reset = ISO8601DateParser.parse(response.weekly.resetsAt)
        else { throw AsideCLIError.malformed }

        let plan = SettingsValue.cleaned(response.plan?.name)
        var details: [ProviderDetailSection] = []
        if let plan {
            try details.append(.init(title: "Subscription", rows: [.init(label: "Plan", value: plan)]))
        }
        if let credits = response.addOnCredits {
            guard credits >= 0 else { throw AsideCLIError.malformed }
            try details.append(.init(
                title: self.creditTitle,
                rows: [.init(label: "Add-on credits", value: credits.formatted())]))
        }
        return UsageSnapshot(
            primary: RateWindow(
                usedPercent: response.weekly.usedPercent,
                windowMinutes: 7 * 24 * 60,
                resetsAt: reset,
                resetDescription: nil),
            secondary: nil,
            details: details,
            updatedAt: Date(),
            identity: ProviderIdentitySnapshot(
                providerID: .aside_cli, accountEmail: nil, accountOrganization: nil, loginMethod: plan),
            dataConfidence: .exact)
    }
}
