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
        TTYCommandRunner.pendingExits.enter()
        let probe = Task<AuthenticationStatus, Error> {
            defer { TTYCommandRunner.pendingExits.leave() }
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
                if workingDirectory == nil, !ClaudeStatusProbe.isDedicatedProbeWorkingDirectory(directory) {
                    let config = ClaudeConfigPaths.configDirectoryEnvironmentKey
                    if let path = env[config], !path.isEmpty, !path.hasPrefix("/") {
                        #if os(macOS)
                        // Claude hashes the literal profile string to select its Keychain service.
                        let secure = ClaudeConfigPaths.secureStorageDirectoryEnvironmentKey
                        env[secure] = env[secure] ?? path
                        #endif
                        env[config] = ClaudeConfigPaths.configRoot(
                            environment: env, workingDirectory: ClaudeConfigPaths.fallbackProfileDirectory()).path
                    }
                }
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

    static func parseStatus(_ output: String) -> AuthenticationStatus? {
        guard let response = try? JSONDecoder().decode(Response.self, from: Data(output.utf8)) else { return nil }
        return response.loggedIn ? .loggedIn : .loggedOut
    }
}
