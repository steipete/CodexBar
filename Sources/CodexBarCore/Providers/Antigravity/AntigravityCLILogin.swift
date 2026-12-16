import Foundation

/// Only the explicit sign-in action may open a browser. agy owns the session throughout.
package enum AntigravityCLILogin {
    package enum Outcome: Sendable, Equatable {
        case signedIn
        case missingCLI
        case requiresUpdate
        case timedOut
        case failed
        case unverified
        case cancelled
    }

    package static func run(environment: [String: String], timeout: TimeInterval = 180) async -> Outcome {
        guard !Task.isCancelled else { return .cancelled }
        guard let binary = BinaryLocator.resolveAntigravityBinary(env: environment) else { return .missingCLI }
        let environment = AntigravityCLIUsageFetchStrategy.childEnvironment(environment)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-agy-login-" + UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: directory) }

            try await AntigravityCLIUsageFetchStrategy.requireSupportedVersion(
                binary: binary, environment: environment, directory: directory)
            try Task.checkCancellation()
            _ = try await SubprocessRunner.run(
                binary: binary,
                arguments: ["login"],
                environment: environment,
                timeout: timeout,
                maxOutputBytes: 65536,
                standardInput: FileHandle.nullDevice,
                currentDirectoryURL: directory,
                reapDescendants: true,
                label: "agy-login")
        } catch {
            // Login output can contain authorization links and account details.
            if Task.isCancelled { return .cancelled }
            switch error {
            case AntigravityStatusProbeError.requiresUpdate: return .requiresUpdate
            case SubprocessRunnerError.timedOut: return .timedOut
            default: return .failed
            }
        }

        // A successful launch alone is insufficient. Verify with the browser guards used for quota reads.
        do {
            _ = try await CLIUsageCommand.run(
                binary: binary,
                arguments: ["login", "--status"],
                environment: environment,
                label: "agy-login-status",
                timeout: 15)
            return .signedIn
        } catch {
            return Task.isCancelled ? .cancelled : .unverified
        }
    }
}
