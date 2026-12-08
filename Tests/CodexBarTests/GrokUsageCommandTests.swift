import Foundation
import Testing
@testable import CodexBarCore

struct GrokUsageCommandTests {
    private struct Fixture {
        let root: URL
        let environment: [String: String]

        func remove() {
            try? FileManager.default.removeItem(at: self.root)
        }
    }

    private func makeFixture(usageLine: String?, usageExit: Int32 = 0) throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("grok-usage-command-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let auth: [String: Any] = [
            "https://auth.x.ai::fake-client": [
                "key": "synthetic-token",
                "refresh_token": "synthetic-refresh",
                "email": "grok@example.com",
                "auth_mode": "oidc",
                "principal_type": "User",
                "expires_at": "2000-01-01T00:00:00Z",
            ],
        ]
        try JSONSerialization.data(withJSONObject: auth).write(to: root.appendingPathComponent("auth.json"))
        let binary = root.appendingPathComponent("grok-fixture")
        let usageBranch = if let usageLine {
            """
            if [ "$1" = "usage" ]; then
                printf '%s\\n' '\(usageLine)'
                exit \(usageExit)
            fi
            """
        } else {
            """
            if [ "$1" = "usage" ]; then
                exit \(usageExit)
            fi
            """
        }
        let script = """
        #!/bin/sh
        if [ "$1" = "--version" ]; then
            printf '%s\\n' 'grok synthetic-version'
            exit 0
        fi
        \(usageBranch)
        IFS= read -r initialize_request
        printf '%s\\n' '{"jsonrpc":"2.0","id":1,"result":{}}'
        IFS= read -r billing_request || exit 0
        printf '%s\\n' '{"jsonrpc":"2.0","id":2,"error":{"code":-32601,"message":"Method not found","data":"unknown ACP extension method: x.ai/billing"}}'
        """
        try script.write(to: binary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        return Fixture(
            root: root,
            environment: [
                "HOME": root.path,
                "GROK_HOME": root.path,
                "GROK_CLI_PATH": binary.path,
                "PATH": "/usr/bin:/bin",
            ])
    }

    @Test
    func `expired bearer still shows grok usage quota when billing method is gone`() async throws {
        let line = #"{"status":"ok","plan":"Super","period":"weekly","usedPercent":12.5,"resetsAt":"2026-12-08T01:56:22Z","payAsYouGo":{"mode":"unlimited","usedCents":0},"partialFailure":null}"#
        let fixture = try self.makeFixture(usageLine: line)
        defer { fixture.remove() }

        let snapshot = try await GrokStatusProbe().fetch(env: fixture.environment)
        let usage = snapshot.toUsageSnapshot()
        let primary = try #require(usage.primary)

        #expect(primary.usedPercent == 12.5)
        #expect(primary.windowMinutes == 7 * 24 * 60)
        #expect(primary.resetsAt == ISO8601DateParser.parse("2026-12-08T01:56:22Z"))
        #expect(usage.identity?.loginMethod == "Super")
        #expect(usage.identity?.accountEmail == "grok@example.com")
        #expect(snapshot.diagnostic == nil)
        #expect(snapshot.billing == nil)
    }

    @Test
    func `unusable grok usage output keeps the missing billing method error`() async throws {
        let fixture = try self.makeFixture(
            usageLine: #"{"status":"ok","plan":"Super","period":"weekly","usedPercent":12.5,"partialFailure":"stale"}"#)
        defer { fixture.remove() }

        await #expect {
            _ = try await GrokStatusProbe().fetch(env: fixture.environment)
        } throws: { error in
            guard case let GrokRPCError.requestFailed(message, code) = error else { return false }
            return code == -32601 && message == "Method not found"
        }
    }
}
