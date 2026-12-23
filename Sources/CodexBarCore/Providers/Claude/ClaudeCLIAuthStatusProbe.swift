import Foundation

enum ClaudeCLIAuthStatusProbe {
    enum AuthenticationStatus: Equatable {
        case loggedIn
        case loggedOut
        case unavailable
    }

    /// Even distinct profiles can share Claude Code's credential store. Never overlap auth commands.
    private static let gate = AsyncOperationGate()

    private struct Response: Decodable {
        let loggedIn: Bool
    }

    @TaskLocal private static var resultOverrideForTesting: Bool?
    @TaskLocal private static var timeoutOverrideForTesting: TimeInterval?

    static func withResultOverrideForTesting<T>(
        _ result: Bool?,
        operation: () async throws -> T) async rethrows -> T
    {
        try await self.$resultOverrideForTesting.withValue(result) {
            try await operation()
        }
    }

    static func withTimeoutOverrideForTesting<T>(
        _ timeout: TimeInterval,
        operation: () async throws -> T) async rethrows -> T
    {
        try await self.$timeoutOverrideForTesting.withValue(timeout) {
            try await operation()
        }
    }

    static func isLoggedIn(
        binary: String,
        environment: [String: String],
        workingDirectory: URL? = nil,
        timeout: TimeInterval = 5) async -> Bool
    {
        await self.authenticationStatus(
            binary: binary,
            environment: environment,
            workingDirectory: workingDirectory,
            timeout: timeout) == .loggedIn
    }

    static func authenticationStatus(
        binary: String,
        environment: [String: String],
        workingDirectory: URL? = nil,
        timeout: TimeInterval = 5) async -> AuthenticationStatus
    {
        if let resultOverrideForTesting = self.resultOverrideForTesting {
            return resultOverrideForTesting ? .loggedIn : .loggedOut
        }
        let id = UUID()
        let probe = Task<AuthenticationStatus, Error> {
            let acquired = await withTaskCancellationHandler {
                await self.gate.acquire(id: id)
            } onCancel: {
                Task { await self.gate.cancel(id: id) }
            }
            guard acquired else { return .unavailable }
            if Task.isCancelled {
                await self.gate.release(id: id)
                return .unavailable
            }
            // Only the waiter is cancelled at the caller's deadline. The child owns the gate through exit.
            let status = await Task {
                let directory = workingDirectory ?? ClaudeStatusProbe.preparedProbeWorkingDirectoryURL()
                var env = ClaudeCLISession.launchEnvironment(baseEnv: environment)
                env["PWD"] = directory.path
                let result = try? await SubprocessRunner.run(
                    binary: binary,
                    arguments: ["auth", "status", "--json"],
                    environment: env,
                    timeout: 60,
                    standardInput: FileHandle.nullDevice,
                    currentDirectoryURL: directory,
                    acceptsNonZeroExit: true,
                    label: "claude-auth-status")
                return result.flatMap { self.parseStatus($0.stdout) } ?? .unavailable
            }.value
            await self.gate.release(id: id)
            return status
        }
        let deadline = self.timeoutOverrideForTesting ?? timeout
        switch await BoundedTaskJoin(sourceTask: probe).value(joinGrace: .seconds(deadline)) {
        case let .value(status): return status
        case .failure, .timedOut: return .unavailable
        }
    }

    static func parseLoggedIn(_ output: String) -> Bool {
        self.parseStatus(output) == .loggedIn
    }

    static func parseStatus(_ output: String) -> AuthenticationStatus? {
        guard let data = output.data(using: .utf8),
              let response = try? JSONDecoder().decode(Response.self, from: data)
        else {
            return nil
        }
        return response.loggedIn ? .loggedIn : .loggedOut
    }
}
