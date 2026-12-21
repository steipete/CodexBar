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

    private func makeFixture(
        usageLine: String?,
        usageExit: Int32 = 0,
        billingResult: String? = nil,
        principal: String = "User",
        expired: Bool = true) throws -> Fixture
    {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("grok-usage-command-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let auth: [String: Any] = [
            "https://auth.x.ai::fake-client": [
                "key": "synthetic-token",
                "refresh_token": "synthetic-refresh",
                "email": "grok@example.com",
                "auth_mode": "oidc",
                "principal_type": principal,
                "expires_at": expired ? "2000-01-01T00:00:00Z" : "2099-01-01T00:00:00Z",
            ],
        ]
        try JSONSerialization.data(withJSONObject: auth).write(to: root.appendingPathComponent("auth.json"))
        let binary = root.appendingPathComponent("grok-fixture")
        let usageBranch = if let usageLine {
            """
            if [ "$1" = "usage" ]; then
                : > "$GROK_HOME/usage-called"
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
        let billingReply = billingResult.map { "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":\($0)}" }
            ?? #"{"jsonrpc":"2.0","id":2,"error":{"code":-32601,"message":"Method not found","# +
            #""data":"unknown ACP extension method: x.ai/billing"}}"#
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
        printf '%s\\n' '\(billingReply)'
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
    func `model endpoint without a percentage explains the missing subscription quota`() async throws {
        let fixture = try self.makeFixture(usageLine: #"{"status":"modelEndpoint"}"#)
        defer { fixture.remove() }

        await #expect {
            _ = try await GrokStatusProbe().fetch(env: fixture.environment)
        } throws: { error in
            let automatic = GrokProviderDescriptor.resolveFallbackError(GrokWebBillingError.missingCredentials, error)
            let rejected = GrokProviderDescriptor.resolveFallbackError(GrokWebBillingError.invalidResponse, error)
            return error.localizedDescription.contains("modelEndpoint")
                && automatic.localizedDescription.contains("SuperGrok OAuth")
                && rejected is GrokWebBillingError
        }
    }

    @Test
    func `expired bearer still shows grok usage quota when billing method is gone`() async throws {
        let line = #"{"status":"ok","plan":"Super","period":"weekly","usedPercent":68.31,"# +
            #""resetsAt":"2026-12-08T01:56:22Z","payAsYouGo":{"mode":"unlimited","usedCents":0},"partialFailure":null}"#
        let fixture = try self.makeFixture(usageLine: line)
        defer { fixture.remove() }

        let snapshot = try await GrokStatusProbe().fetch(env: fixture.environment)
        let usage = snapshot.toUsageSnapshot()
        let primary = try #require(usage.primary)

        #expect(primary.usedPercent == 68.31)
        #expect(primary.windowMinutes == 7 * 24 * 60)
        #expect(primary.resetsAt == ISO8601DateParser.parse("2026-12-08T01:56:22Z"))
        #expect(usage.identity?.loginMethod == "Super")
        #expect(usage.identity?.accountEmail == "grok@example.com")
        #expect(snapshot.diagnostic == nil)
        #expect(snapshot.billing == nil)
    }

    @Test(arguments: ["0", "1", "0.0", "1.0"])
    func `numeric zero and one recover weekly grok quota`(literal: String) async throws {
        let line = #"{"status":"ok","period":"weekly","usedPercent":\#(literal),"# +
            #""resetsAt":"2026-12-08T01:56:22Z","partialFailure":null}"#
        let fixture = try self.makeFixture(usageLine: line)
        defer { fixture.remove() }

        let snapshot = try await GrokStatusProbe().fetch(env: fixture.environment)
        let primary = try #require(snapshot.toUsageSnapshot().primary)

        let expected = try #require(Double(literal))
        #expect(primary.usedPercent == expected)
        #expect(primary.windowMinutes == 7 * 24 * 60)
        #expect(primary.resetsAt == ISO8601DateParser.parse("2026-12-08T01:56:22Z"))
        #expect(snapshot.diagnostic == nil)
    }

    @Test(arguments: ["true", "false", "null", "-1", "101"])
    func `invalid grok usage values keep the missing billing method error`(literal: String) async throws {
        let fixture = try self.makeFixture(usageLine: """
        {"status":"ok","period":"weekly","usedPercent":\(literal),"partialFailure":null}
        """)
        defer { fixture.remove() }

        await #expect {
            _ = try await GrokStatusProbe().fetch(env: fixture.environment)
        } throws: { error in
            guard case let GrokRPCError.requestFailed(message, code) = error else { return false }
            return code == -32601 && message == "Method not found"
        }
    }

    @Test
    func `pretty printed grok usage json still recovers weekly quota`() async throws {
        let line = """
        {
          "status": "ok",
          "plan": "Super",
          "period": "weekly",
          "usedPercent": 13.5,
          "resetsAt": "2026-12-15T01:56:22Z",
          "partialFailure": null
        }
        """
        let fixture = try self.makeFixture(usageLine: line)
        defer { fixture.remove() }

        let snapshot = try await GrokStatusProbe().fetch(env: fixture.environment)
        let primary = try #require(snapshot.toUsageSnapshot().primary)

        #expect(primary.usedPercent == 13.5)
        #expect(primary.windowMinutes == 7 * 24 * 60)
        #expect(primary.resetsAt == ISO8601DateParser.parse("2026-12-15T01:56:22Z"))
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

    @Test
    func `working ACP billing does not invoke the usage command`() async throws {
        let fixture = try self.makeFixture(
            usageLine: #"{"status":"ok","period":"weekly","usedPercent":90,"partialFailure":null}"#,
            billingResult: #"{"monthlyLimit":{"val":100},"usage":{"totalUsed":{"val":25}}}"#)
        defer { fixture.remove() }

        let snapshot = try await GrokStatusProbe().fetch(env: fixture.environment)
        #expect(snapshot.billing?.monthlyUsedPercent == 25)
        #expect(snapshot.webBilling == nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("usage-called").path))
    }

    @Test
    func `missing reset and unknown period do not invent a quota window`() async throws {
        let fixture = try self.makeFixture(
            usageLine: #"{"status":"ok","period":"monthly","usedPercent":23,"partialFailure":null}"#)
        defer { fixture.remove() }

        let snapshot = try await GrokStatusProbe().fetch(env: fixture.environment)
        let primary = try #require(snapshot.toUsageSnapshot().primary)
        #expect(primary.usedPercent == 23)
        #expect(primary.windowMinutes == nil)
        #expect(primary.resetsAt == nil)
    }

    @Test
    func `command failure preserves the missing billing method error`() async throws {
        let fixture = try self.makeFixture(
            usageLine: #"{"status":"ok","period":"weekly","usedPercent":23,"partialFailure":null}"#,
            usageExit: 1)
        defer { fixture.remove() }

        await #expect {
            _ = try await GrokStatusProbe().fetch(env: fixture.environment)
        } throws: { error in
            guard case let GrokRPCError.requestFailed(_, code) = error else { return false }
            return code == -32601
        }
    }

    @Test
    func `auto command recovery runs only after the initial CLI attempt`() async throws {
        let fixture = try self.makeFixture(
            usageLine: #"{"status":"ok","period":"weekly","usedPercent":68.31,"partialFailure":null}"#)
        defer { fixture.remove() }
        let browsers = BrowserDetection(cacheTTL: 0)
        let context = ProviderFetchContext(
            runtime: .cli,
            sourceMode: .auto,
            includeCredits: false,
            includeOptionalUsage: false,
            webTimeout: 1,
            webDebugDumpHTML: false,
            verbose: false,
            env: fixture.environment,
            settings: nil,
            fetcher: UsageFetcher(environment: fixture.environment),
            claudeFetcher: ClaudeUsageFetcher(browserDetection: browsers),
            browserDetection: browsers)
        let strategies = await GrokProviderDescriptor.descriptor.fetchPlan.pipeline.resolveStrategies(context)
        // Model unavailable web sources without importing cookies or making network requests.
        let pipeline = ProviderFetchPipeline(resolveStrategies: { _ in strategies.filter { $0.kind == .cli } })
        let outcome = await pipeline.fetch(context: context, provider: .grok)
        let result = try outcome.result.get()
        #expect(outcome.attempts.map(\.strategyID) == ["grok.cli", "grok.cli-recovery"])
        #expect(outcome.attempts.first?.errorDescription?.contains("Method not found") == true)
        #expect(result.strategyID == "grok.cli-recovery")
        #expect(result.usage.primary?.usedPercent == 68.31)
    }

    @Test(arguments: [false, true])
    func `team principals never borrow command quota`(expired: Bool) async throws {
        let fixture = try self.makeFixture(
            usageLine: #"{"status":"ok","period":"weekly","usedPercent":80,"partialFailure":null}"#,
            principal: "Team",
            expired: expired)
        defer { fixture.remove() }
        let credentials = try GrokCredentialsStore.load(env: fixture.environment)
        #expect(credentials.isTeamPrincipal)
        #expect(credentials.isExpired == expired)
        var probe = GrokStatusProbe()
        probe.settingsTransport = ProviderHTTPTransportHandler { request in
            let response = try #require(HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (Data(#"{"subscription_tier_display":"Team"}"#.utf8), response)
        }
        if expired {
            await #expect {
                _ = try await probe.fetch(env: fixture.environment)
            } throws: { error in
                guard case let GrokRPCError.requestFailed(_, code) = error else { return false }
                return code == -32601
            }
        } else {
            let snapshot = try await probe.fetch(env: fixture.environment)
            #expect(snapshot.toUsageSnapshot().primary == nil)
            #expect(snapshot.diagnostic == GrokStatusProbe.teamUsageUnavailableMessage)
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("usage-called").path))
    }
}
