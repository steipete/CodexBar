import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct AntigravityCLILoginTests {
    @Test
    func `sign-in repairs a signed-out profile and refreshes live quota without a second login`() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let store = fixture.store
        let implementation = AntigravityProviderImplementation()
        try AntigravityStatusLine.capture(
            Data(#"{"quota":{"gemini-5h":{"remaining_fraction":0.9}}}"#.utf8),
            at: Date(),
            to: AntigravityStatusLine.fileURL(home: fixture.home))
        await store.refreshProvider(.antigravity, allowDisabled: true)
        #expect(store.sourceLabel(for: .antigravity) == "statusline")
        #expect(store.diagnostic(for: .antigravity)?.contains("agy login") == true)
        #expect(try fixture.commands() == ["usage --json"])

        let outcome = await implementation.signIn(store: store)
        #expect(outcome == .signedIn)
        #expect(store.sourceLabel(for: .antigravity) == "cli")
        #expect(store.diagnostic(for: .antigravity) == nil)
        #expect(store.snapshot(for: .antigravity)?.primary?.usedPercent == 25)
        await store.refreshProvider(.antigravity, allowDisabled: true)
        #expect(try fixture.commands() == ["usage --json", "login", "login --status", "usage --json", "usage --json"])
    }

    @Test
    func `passive source cannot start an interactive login`() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let implementation = AntigravityProviderImplementation()
        let context = ProviderMenuLoginContext(
            provider: .antigravity,
            store: fixture.store,
            settings: fixture.store.settings,
            account: AccountInfo(email: nil, plan: nil),
            hasAccount: false)
        #expect(implementation.loginMenuAction(context: context)?.action == .switchAccount(.antigravity))
        fixture.store.settings.antigravityUsageDataSource = .statusline
        #expect(implementation.loginMenuAction(context: context)?.action == .providerSettings(.antigravity))
        let outcome = await implementation.signIn(store: fixture.store)
        #expect(outcome == .cancelled)
        #expect(try fixture.commands().isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func `cancelling browser sign-in stops the CLI before verification`() async throws {
        let fixture = try Fixture(mode: "wait")
        defer { fixture.cleanUp() }
        let task = Task { await AntigravityProviderImplementation().signIn(store: fixture.store) }
        defer { task.cancel() }
        let pid = try await KiroProcessTestSupport.waitForPID(in: fixture.home.appendingPathComponent("pid"))
        task.cancel()
        #expect(await task.value == .cancelled)
        #expect(kill(pid, 0) == -1)
        #expect(try fixture.commands() == ["login"])
    }

    @Test(arguments: ["failed", "unverified"])
    func `login failures never refresh quota or expose CLI output`(mode: String) async throws {
        let fixture = try Fixture(mode: mode)
        defer { fixture.cleanUp() }
        let outcome = await AntigravityProviderImplementation().signIn(store: fixture.store)
        #expect(outcome == (mode == "failed" ? .failed : .unverified))
        #expect(try fixture.commands() == (mode == "failed" ? ["login"] : ["login", "login --status"]))
        #expect(fixture.store.snapshot(for: .antigravity) == nil)
    }

    @Test
    func `missing and old binaries cannot launch a login`() async throws {
        let fixture = try Fixture(mode: "old")
        defer { fixture.cleanUp() }
        let outcome = await AntigravityProviderImplementation().signIn(store: fixture.store)
        #expect(outcome == .requiresUpdate)
        #expect(try fixture.commands().isEmpty)
        let missing = await AntigravityCLILogin.run(environment: ["ANTIGRAVITY_CLI_PATH": ""])
        #expect(missing == .missingCLI)
    }

    @MainActor
    private struct Fixture {
        let home: URL
        let store: UsageStore

        init(mode: String = "success") throws {
            let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            self.home = home
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
            let binary = home.appendingPathComponent("agy")
            try Self.script.write(to: binary, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
            try Data().write(to: home.appendingPathComponent("commands"))
            let settings = testSettingsStore(
                suiteName: "AntigravityCLILoginTests-\(home.lastPathComponent)",
                userDefaults: InMemoryUserDefaults(),
                config: testConfigWithAllProvidersDisabled(),
                keychainAccessPolicy: .init(setDisabled: { _ in }, isExplicitlyDisabled: { true }))
            settings.providerDetectionCompleted = true
            settings.statusChecksEnabled = false
            self.store = UsageStore(
                fetcher: UsageFetcher(environment: [:]),
                browserDetection: BrowserDetection(cacheTTL: 0),
                settings: settings,
                startupBehavior: .testing,
                environmentBase: [
                    "HOME": home.path, "PATH": "/usr/bin:/bin", "ANTIGRAVITY_CLI_PATH": binary.path,
                    "AGY_CLI_FORCE_FILE_TOKEN_STORAGE": "1", "ANTIGRAVITY_OAUTH_CLIENT_SECRET": "retired",
                    "FIXTURE_MODE": mode,
                ])
        }

        func commands() throws -> [String] {
            try String(contentsOf: self.home.appendingPathComponent("commands"), encoding: .utf8)
                .split(separator: "\n").map(String.init)
        }

        func cleanUp() {
            self.store.settings.configPersistTask?.cancel()
            self.store.settings.configFileWatcher?.stop()
            try? FileManager.default.removeItem(at: self.home)
        }

        private static let script = #"""
        #!/bin/sh
        set -eu
        [ "$AGY_CLI_FORCE_FILE_TOKEN_STORAGE" = 1 ]
        [ "$AGY_CLI_DISABLE_AUTO_UPDATE" = true ]
        [ -z "${ANTIGRAVITY_OAUTH_CLIENT_SECRET+x}" ]
        if [ "$1" = --version ]; then
          if [ "$FIXTURE_MODE" = old ]; then echo 1.5.21; else echo 1.5.29; fi
          exit 0
        fi
        echo "$*" >> "$HOME/commands"
        if [ "$*" = login ]; then
          [ -z "${BROWSER:-}" ]
          if [ "$FIXTURE_MODE" = failed ]; then echo 'private login URL' >&2; exit 1; fi
          if [ "$FIXTURE_MODE" = wait ]; then
            echo $$ > "$HOME/pid.tmp"
            /bin/mv "$HOME/pid.tmp" "$HOME/pid"
            exec /bin/sleep 30
          fi
          touch "$HOME/session"
          exit 0
        fi
        [ -x "$BROWSER" ]
        if [ "$*" = "login --status" ]; then
          [ "$FIXTURE_MODE" != unverified ] && [ -f "$HOME/session" ] || exit 1
          exit 0
        fi
        [ "$*" = "usage --json" ]
        if [ ! -f "$HOME/session" ]; then echo invalid_grant >&2; exit 1; fi
        echo '{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-5h","remaining_fraction":0.75}]}]}'
        """#
    }
}
