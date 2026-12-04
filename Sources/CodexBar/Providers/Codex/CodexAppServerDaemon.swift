import CodexBarCore
import Foundation

@MainActor
struct CodexAppServerDaemon {
    private struct PIDRecord: Decodable { let pid: Int32 }
    private struct Version: Decodable {
        let status: String
        let socketPath: String
    }

    var isAppServerProcess: (Int32) -> Bool = CodexHomeScope.isAppServerProcess
    var readVersion: ([String: String]) async throws -> String = Self.readVersionOutput

    func manualRestartNoteIfRunning(homeURL: URL, environment: [String: String]) async -> String? {
        let home = homeURL.resolvingSymlinksInPath().standardizedFileURL
        let hasMatchingPID = ["daemon.pid", "app-server.pid"].contains { name in
            let url = home.appendingPathComponent("app-server-daemon/\(name)")
            guard let data = try? Data(contentsOf: url),
                  let record = try? JSONDecoder().decode(PIDRecord.self, from: data)
            else { return false }
            return self.isAppServerProcess(record.pid)
        }
        let socket = home.appendingPathComponent("app-server-control/app-server-control.sock")
        // Desktop-owned servers can expose a control socket without publishing either PID record.
        guard hasMatchingPID || FileManager.default.fileExists(atPath: socket.path) else { return nil }
        let env = CodexHomeScope.scopedEnvironment(base: environment, codexHome: home.path)
        let log = CodexBarLog.logger("codex-account-promotion")
        do {
            let output = try await self.readVersion(env)
            let version = try JSONDecoder().decode(Version.self, from: Data(output.utf8))
            guard version.status == "running",
                  URL(fileURLWithPath: version.socketPath).resolvingSymlinksInPath().standardizedFileURL ==
                  socket.resolvingSymlinksInPath().standardizedFileURL
            else { return nil }
            log.info("Codex background server needs a manual restart after account promotion")
        } catch {
            log.warning("Codex background server detection failed after account promotion")
        }
        // A matching home does not establish ownership: these servers may be serving active turns.
        return L("Account switched; restart the Codex background server manually.")
    }

    private static func readVersionOutput(environment: [String: String]) async throws -> String {
        var env = environment
        let loginPATH = LoginShellPathCache.shared.current
        env["PATH"] = PathBuilder.effectivePATH(purposes: [.rpc, .nodeTooling], env: env, loginPATH: loginPATH)
        guard let binary = BinaryLocator.resolveCodexBinary(env: env, loginPATH: loginPATH) else {
            // Provider-specific by design: this operation requires the Codex CLI.
            throw SubprocessRunnerError.binaryNotFound("codex")
        }
        let result = try await SubprocessRunner.run(
            binary: binary,
            arguments: ["app-server", "daemon", "version"],
            environment: env,
            timeout: 10,
            label: "codex-daemon-version")
        return result.stdout
    }
}
