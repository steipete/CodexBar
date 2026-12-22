import Foundation
import Security
import Testing
@testable import CodexBarCore

@Suite(.serialized)
struct MuseCLIUsageTests {
    private static let quota = """
    {"schemaVersion":1,"allowance":{"tier":"Muse Code Max Usage",
    "window":{"usedPercent":17.25,"resetsAtMs":1796452519000},
    "weekly":{"usedPercent":90,"resetsAtMs":1796601600000},
    "asOfMs":1796435012227,"source":"mint"},"reason":null,"hint":null}
    """

    @Test
    func `v1 CLI preserves quota units and observation time without inventing an email`() throws {
        let snapshot = try MuseCLIUsage.parse(Data(Self.quota.utf8), now: Date(timeIntervalSince1970: 1_796_435_100))
        #expect(snapshot.primary?.usedPercent == 17.25)
        #expect(snapshot.primary?.windowMinutes == 300)
        #expect(snapshot.primary?.resetsAt == Date(timeIntervalSince1970: 1_796_452_519))
        #expect(snapshot.secondary?.usedPercent == 90)
        #expect(snapshot.secondary?.windowMinutes == 10080)
        #expect(snapshot.secondary?.resetsAt == Date(timeIntervalSince1970: 1_796_601_600))
        #expect(snapshot.updatedAt == Date(timeIntervalSince1970: 1_796_435_012.227))
        #expect(snapshot.loginMethod(for: .muse) == "Muse Code Max Usage")
        #expect(snapshot.identity?.accountEmail == nil)
        #expect(snapshot.details.isEmpty)
        #expect(snapshot.dataConfidence == .exact)
    }

    @Test
    func `an idle window stays absent and zero percent is a measured reading`() throws {
        let now = Date()
        let output = #"{"schemaVersion":1,"allowance":{"weekly":{"usedPercent":0,"resetsAtMs":0}}}"#
        let snapshot = try MuseCLIUsage.parse(Data(output.utf8), now: now)
        #expect(snapshot.primary == nil)
        #expect(snapshot.secondary?.usedPercent == 0)
        #expect(snapshot.secondary?.resetsAt == nil)
        #expect(snapshot.updatedAt == now)
    }

    @Test
    func `explicit durations and percentage bounds match subscription metrics`() throws {
        let body = """
        {"schemaVersion":1,"allowance":{"window":{"usedPercent":250,"windowDurationMins":120},
        "weekly":{"usedPercent":-1}}}
        """
        let snapshot = try MuseCLIUsage.parse(Data(body.utf8))
        #expect(snapshot.primary?.windowMinutes == 120)
        #expect(snapshot.primary?.usedPercent == 100)
        #expect(snapshot.secondary?.usedPercent == 0)
    }

    @Test
    func `future observation time cannot hide later refreshes`() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let snapshot = try MuseCLIUsage.parse(Data(Self.quota.utf8), now: now)
        #expect(snapshot.updatedAt == now)
        #expect(snapshot.primary?.resetsAt == Date(timeIntervalSince1970: 1_796_452_519))
    }

    @Test
    func `a manual refresh reads changing usage without reusing an earlier weekly value`() async throws {
        let fixture = try Fixture(script: "echo '\(Self.quota)'")
        defer { fixture.remove() }
        let first = await fixture.refresh(interaction: .background)
        #expect(try first.result.get().usage.primary?.usedPercent == 17.25)
        try fixture.writeScript(#"echo '{"schemaVersion":1,"allowance":{"window":{"usedPercent":71}}}'"#)
        let second = await fixture.refresh(interaction: .userInitiated)
        let updated = try second.result.get().usage
        #expect(updated.primary?.usedPercent == 71)
        #expect(updated.secondary == nil)
        #expect(fixture.preflights.value == 0)
    }

    @Test(arguments: [
        #"{"schemaVersion":1,"allowance":{}}"#,
        #"{"schemaVersion":1,"allowance":{"window":{"usedPercent":1}},"reason":"not_logged_in"}"#,
        "not-json", "{}", #"{"schemaVersion":1}"#,
        #"{"schemaVersion":2,"allowance":{"window":{"usedPercent":10}}}"#,
        #"{"schemaVersion":1,"allowance":{"window":{"usedPercent":"27"}}}"#,
        #"{"schemaVersion":1,"allowance":{"window":{"usedPercent":true}}}"#,
        #"{"schemaVersion":1,"allowance":{"weekly":{"usedPercent":33,"windowDurationMins":0}}}"#,
    ])
    func `malformed or newer schemas never return spurious quota`(input: String) {
        #expect(throws: MuseCLIError.malformed) { try MuseCLIUsage.parse(Data(input.utf8)) }
    }

    @Test
    func `explicit CLI path must be absolute and cannot fall back to the installed Muse`() {
        for path in ["./muse", "/nonexistent/muse", "/tmp"] {
            #expect(MuseCLIFetchStrategy.executable(environment: ["MUSE_CLI_PATH": path]) == nil)
        }
    }

    @Test(arguments: [ProviderInteraction.background, .userInitiated])
    func `manual and scheduled refresh use Muse even when CodexBar lacks a Keychain grant`(
        interaction: ProviderInteraction) async throws
    {
        let fixture = try Fixture(script: """
        [ "$#" = 2 ] && [ "$1" = usage ] && [ "$2" = --json ] || exit 80
        [ -z "$UNRELATED_VALUE" ] && [ -x "$BROWSER" ] && ! read -r input || exit 81
        [ -f "$MUSE_AUTH_PATH" ] || exit 82
        /bin/cat <<'JSON'
        \(Self.quota)
        JSON
        """)
        defer { fixture.remove() }
        for _ in 0..<2 {
            let outcome = await fixture.refresh(interaction: interaction)
            let fetched = try outcome.result.get()
            #expect(fetched.sourceLabel == "cli")
            #expect(fetched.observedAt == fetched.usage.updatedAt)
            #expect(fetched.usage.secondary?.usedPercent == 90)
            #expect(outcome.attempts.map(\.strategyID) == ["muse.cli"])
        }
        #expect(fixture.preflights.value == 0)
    }

    @Test(arguments: [
        "echo private-fixture >&2; exit 3",
        "echo private-fixture",
        #"echo '{"schemaVersion":1,"allowance":null,"reason":"no_allowance"}'"#,
        #"echo '{"schemaVersion":1,"allowance":null,"reason":"unknown","hint":"private-fixture"}'"#,
        #"echo '{"schemaVersion":1,"allowance":{}}'"#,
        #"echo '{"schemaVersion":1,"allowance":null,"reason":"api_key","hint":"private-fixture"}'"#,
    ])
    func `command and login errors stay redacted without retrying the foreign credential`(
        script: String) async throws
    {
        let fixture = try Fixture(script: script)
        defer { fixture.remove() }
        let outcome = await fixture.refresh()
        guard case let .failure(error) = outcome.result else { Issue.record("Unexpected success"); return }
        #expect(!error.localizedDescription.contains("private-fixture"))
        #expect(outcome.attempts.map(\.strategyID) == ["muse.cli"])
        #expect(fixture.preflights.value == 0)
    }

    @Test(arguments: [
        #"echo '{"schemaVersion":1,"allowance":null,"reason":"server_sent_no_usage"}'"#,
        #"echo '{"schemaVersion":1,"allowance":null,"reason":"no_usage"}'"#,
    ])
    func `browser team fallback cannot request a new grant`(script: String) async throws {
        let fixture = try Fixture(script: script)
        defer { fixture.remove() }
        let result = await fixture.refresh()
        #expect(result.attempts.map(\.strategyID) == ["muse.cli", "muse.oauth"])
        #expect(fixture.preflights.value == 1)
        #expect(throws: MuseCLIError.self) { try result.result.get() }
        let cliOnly = await fixture.refresh(mode: .cli)
        #expect(cliOnly.attempts.map(\.strategyID) == ["muse.cli"])
        #expect(fixture.preflights.value == 1)
    }

    @Test
    func `background refresh checks support once per installed build and never prompts an older build`() async throws {
        let fixture = try Fixture(script: "exit 90")
        defer { fixture.remove() }
        let version = fixture.root.appendingPathComponent(".muse-version")
        try fixture.writeScript(#"exec "$HOME/muse-bin-$(cat "$HOME/.muse-version")" "$@""#, advertiseUsage: false)
        for build in ["1.5.1-R123", "1.4.12-R123"] {
            let executable = fixture.root.appendingPathComponent("muse-bin-" + build)
            let script = """
            #!/bin/sh
            [ "$MUSE_NO_AUTO_UPDATE" = 1 ] && [ "$MUSE_LOGIN" = 0 ] || exit 88
            echo "\(build) $*" >> "$HOME/calls"
            if [ "$1" = --help ]; then
                echo 'Commands:'
                echo '  \(build == "1.5.1-R123" ? "usage" : "login")   Show details'
                exit 0
            fi
            [ "$MUSE_LAUNCHER_INSTALL" = 0 ] && [ -x "$BROWSER" ] || exit 89
            echo '\(Self.quota)'
            """
            try Data(script.utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
            try Data(build.utf8).write(to: version)
            for _ in 0..<2 {
                let outcome = await fixture.refresh(interaction: .background)
                if build == "1.5.1-R123" {
                    #expect((try? outcome.result.get().sourceLabel) == "cli")
                } else {
                    #expect(throws: MuseCLIError.unsupported) { try outcome.result.get() }
                }
            }
        }
        let calls = try String(contentsOf: fixture.root.appendingPathComponent("calls"), encoding: .utf8)
        #expect(calls.components(separatedBy: .newlines).filter { !$0.isEmpty } == [
            "1.5.1-R123 --help", "1.5.1-R123 usage --json", "1.5.1-R123 usage --json", "1.4.12-R123 --help",
        ])
    }

    @Test
    func `an older CLI never receives usage as a prompt`() async throws {
        let fixture = try Fixture(script: "exit 90")
        defer { fixture.remove() }
        try fixture.writeScript("""
        if [ "$1" = --help ]; then
            printf '%s\\n' 'Usage: muse [PROMPT]' 'Commands:' '  usage-report  Show usage' 'Options:' '  usage details'
            exit 0
        fi
        touch "$HOME/unexpected"
        exit 90
        """, advertiseUsage: false)
        for mode in [ProviderSourceMode.auto, .cli] {
            let result = await fixture.refresh(mode: mode)
            #expect(throws: MuseCLIError.unsupported) { try result.result.get() }
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("unexpected").path))
        #expect(fixture.preflights.value == 1)
    }

    @Test
    func `signed out CLI reports missing login without leaking the command output`() async throws {
        let fixture = try Fixture(script: "echo 'muse usage: not logged in: private-fixture' >&2; exit 1")
        defer { fixture.remove() }
        let result = await fixture.refresh()
        #expect(throws: MuseUsageError.missingCredentials) { try result.result.get() }
        #expect(fixture.preflights.value == 0)
    }

    @Test
    func `no quota with browser access turned off never requests OAuth`() async throws {
        let fixture =
            try Fixture(script: #"echo '{"schemaVersion":1,"allowance":null,"reason":"server_sent_no_usage"}'"#)
        defer { fixture.remove() }
        let result = await fixture.refresh(cookieSource: .off)
        #expect(throws: MuseCLIError.self) { try result.result.get() }
        #expect(result.attempts.map(\.strategyID) == ["muse.cli"])
        #expect(fixture.preflights.value == 0)
    }

    @Test
    func `disabled Keychain and inline logins never use an ambient CLI`() async throws {
        let fixture = try Fixture(script: "exit 9")
        defer { fixture.remove() }
        let cli = await fixture.refresh(mode: .cli, disabled: true)
        #expect(throws: MuseUsageError.keychainAccessDisabled) { try cli.result.get() }
        let disabled = await fixture.refresh(disabled: true)
        #expect(disabled.attempts.first?.wasAvailable == false)
        #expect(throws: MuseUsageError.keychainAccessDisabled) { try disabled.result.get() }
        let inline = #"{"providers":{"meta":{"mechanism":"oauth","access_token":"invalid-fixture"}}}"#
        try Data(inline.utf8).write(to: fixture.auth)
        let file = await fixture.refresh()
        #expect(file.attempts.first?.wasAvailable == false)
        #expect(throws: MuseUsageError.invalidCredentials) { try file.result.get() }
        #expect(fixture.preflights.value == 0)
    }

    @Test
    func `missing CLI never turns a manual Auto refresh into another password request`() async throws {
        let fixture = try Fixture(script: "exit 2")
        defer { fixture.remove() }
        try FileManager.default.removeItem(at: fixture.binary)
        let outcome = await fixture.refresh()
        #expect(outcome.attempts.first?.wasAvailable == false)
        #expect(throws: MuseUsageError.keychainAccessNotGranted) { try outcome.result.get() }
        #expect(fixture.preflights.value == 1)
    }

    @Test
    func `CLI timeouts and oversized responses stay bounded`() async throws {
        let fixture = try Fixture(script: "exec /bin/sleep 15")
        defer { fixture.remove() }
        await #expect(throws: SubprocessRunnerError.self) {
            try await MuseCLIFetchStrategy.fetchUsage(binary: fixture.binary.path, environment: [:], timeout: 0.1)
        }
        try fixture.writeScript("/usr/bin/yes x | /usr/bin/head -c 1100000")
        await #expect(throws: SubprocessRunnerError.self) {
            try await MuseCLIFetchStrategy.fetchUsage(binary: fixture.binary.path, environment: [:])
        }
    }
}

extension MuseCLIUsageTests {
    private struct Fixture: Sendable {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var binary: URL {
            self.root.appendingPathComponent("muse")
        }

        var auth: URL {
            self.root.appendingPathComponent("auth.json")
        }

        let preflights = LockIsolated(0)

        init(script: String) throws {
            try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
            let login = #"{"providers":{"meta":{"mechanism":"oauth","storage":"keychain"}}}"#
            try Data(login.utf8).write(to: self.auth)
            try self.writeScript(script)
        }

        func writeScript(_ body: String, advertiseUsage: Bool = true) throws {
            var script = """
            #!/bin/sh
            [ "$MUSE_NO_AUTO_UPDATE" = 1 ] && [ "$MUSE_LOGIN" = 0 ] && [ "$MUSE_LAUNCHER_INSTALL" = 0 ] || exit 82

            """
            if advertiseUsage {
                script += "if [ \"$1\" = --help ]; then echo 'Commands:'; echo '  usage   Show quota'; exit 0; fi\n"
            }
            try Data((script + body + "\n").utf8).write(to: self.binary)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: self.binary.path)
        }

        func remove() {
            try? FileManager.default.removeItem(at: self.root)
        }

        func refresh(
            interaction: ProviderInteraction = .userInitiated,
            mode: ProviderSourceMode = .auto,
            cookieSource: ProviderCookieSource = .auto,
            disabled: Bool = false) async -> ProviderFetchOutcome
        {
            let context = ProviderFetchTestFixture.make(
                runtime: .app,
                sourceMode: mode,
                env: [
                    "MUSE_AUTH_PATH": self.auth.path,
                    "MUSE_CLI_PATH": self.binary.path,
                    "HOME": self.root.path,
                    "PATH": "/usr/bin:/bin",
                    "UNRELATED_VALUE": "private-fixture",
                ],
                settings: .make(muse: .init(cookieSource: cookieSource, manualCookieHeader: nil, webTeamID: "42")),
                browserDetection: BrowserDetection(homeDirectory: self.root.path))
            let prompt: (KeychainPromptContext) -> Void = { _ in Issue.record("Unexpected prompt") }
            let read: @Sendable ([String: Any]) -> (OSStatus, Data?) = { _ in
                Issue.record("Unexpected credential read")
                return (errSecAuthFailed, nil)
            }
            return await KeychainAccessGate.withTaskOverrideForTesting(disabled) {
                await KeychainAccessPreflight.withPartitionCheckOverrideForTesting { _, _, _ in
                    self.preflights.setValue(self.preflights.value + 1)
                    return .interactionRequired
                } operation: {
                    await KeychainPromptHandler.withHandlerForTesting(prompt) {
                        await MuseCredentials.$keychainReadOverrideForTesting.withValue(read) {
                            await BrowserCookieAccessGate.withIsolatedStateForTesting {
                                await BrowserCookieAccessGate.withExplicitRetry {
                                    await ProviderInteractionContext.$current.withValue(interaction) {
                                        await MuseProviderDescriptor.descriptor.fetchOutcome(context: context)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
