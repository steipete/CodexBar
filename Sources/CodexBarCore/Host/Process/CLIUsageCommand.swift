import Foundation

/// Noninteractive JSON usage commands. The signed-in CLI owns all access to the account.
enum CLIUsageCommand {
    static let timeout: TimeInterval = 90

    static func run(
        binary: String?,
        arguments: [String],
        environment: [String: String],
        label: String,
        timeout: TimeInterval = Self.timeout,
        preflight: (@Sendable (URL) async throws -> Void)? = nil) async throws -> Data
    {
        try Task.checkCancellation()
        guard let binary else { throw SubprocessRunnerError.binaryNotFound(label) }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-" + label + "-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }

        do {
            try await preflight?(directory)
            // A signed-out refresh must not start an interactive browser login.
            var environment = environment
            for command in ["open", "xdg-open"] {
                guard FileManager.default.createFile(
                    atPath: directory.appendingPathComponent(command).path,
                    contents: Data("#!/bin/sh\nexit 1\n".utf8),
                    attributes: [.posixPermissions: 0o700])
                else { throw SubprocessRunnerError.launchFailed(label) }
            }
            environment["PATH"] = directory.path + ":" + PathBuilder.effectivePATH(
                purposes: [.tty], env: environment, loginPATH: LoginShellPathCache.shared.current)
            environment["BROWSER"] = directory.appendingPathComponent("open").path
            let result = try await SubprocessRunner.run(
                binary: binary,
                arguments: arguments,
                environment: environment,
                timeout: timeout,
                maxOutputBytes: 1_048_576,
                standardInput: FileHandle.nullDevice,
                currentDirectoryURL: directory,
                reapDescendants: true,
                label: label)
            try Task.checkCancellation()
            return Data(result.stdout.utf8)
        } catch {
            try Task.checkCancellation()
            throw error
        }
    }

    /// The executable capability is account-independent; retain only the most recently used binary.
    actor ExecutableCache<Value: Sendable> {
        private struct ExecutableIdentity: Equatable {
            let path: String
            let modified: Date
            let size: UInt64
            let inode: UInt64
        }

        private var cached: (identity: ExecutableIdentity, value: Value)?

        func resolve(
            binary: String,
            probe: @Sendable () async throws -> Value?) async throws -> Value?
        {
            let path = URL(fileURLWithPath: binary).resolvingSymlinksInPath().path
            guard FileManager.default.isExecutableFile(atPath: path),
                  let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  let modified = attributes[.modificationDate] as? Date,
                  let size = (attributes[.size] as? NSNumber)?.uint64Value,
                  let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
            else { return try await probe() }
            let identity = ExecutableIdentity(path: path, modified: modified, size: size, inode: inode)
            if let cached, cached.identity == identity { return cached.value }
            let value = try await probe()
            try Task.checkCancellation()
            if let value { self.cached = (identity, value) }
            return value
        }
    }

    static func requiresSignIn(_ message: String) -> Bool {
        let text = message.lowercased()
        return self.signInMarkers.contains { text.contains($0) }
    }

    private static let signInMarkers = [
        "not logged in",
        "not signed in",
        "unauthenticated",
        "authentication required",
        "login required",
        "please log in",
        "please sign in",
        "no credential is configured",
    ]
}
