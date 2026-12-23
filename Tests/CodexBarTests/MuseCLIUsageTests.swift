import Foundation
import Security
import Testing
@testable import CodexBar
@testable import CodexBarCore

struct MuseCLIUsageTests {
    private static let quota = """
    {"schemaVersion":1,"allowance":{"tier":"Muse Code Max Usage",
    "window":{"usedPercent":17.25,"resetsAtMs":1796452519000},
    "weekly":{"usedPercent":90,"resetsAtMs":1796601600000},
    "asOfMs":1796435012227,"source":"mint"},"reason":null,"hint":null}
    """

    @MainActor
    @Test(arguments: [false, true])
    func `anonymous CLI usage neither inherits nor seeds account history`(hasPriorAccount: Bool) async throws {
        let store = UsageStorePlanUtilizationTests.makeStore()
        store.settings.historicalTrackingEnabled = true
        let first = UsageStorePlanUtilizationTests.makeSnapshot(provider: .muse, email: "first@example.test")
        let now = Date()
        if hasPriorAccount {
            store._setSnapshotForTesting(first, provider: .muse)
            await store.recordPlanUtilizationHistorySample(provider: .muse, snapshot: first, now: now)
            #expect(!store.planUtilizationHistory(for: .muse).isEmpty)
        }
        let previous = store.planUtilizationHistory[.muse]
        let anonymous = try MuseCLIUsage.parse(Self.quota)
        store._setSnapshotForTesting(anonymous, provider: .muse)
        await store.recordPlanUtilizationHistorySample(
            provider: .muse, snapshot: anonymous, now: now.addingTimeInterval(3600))
        #expect(store.planUtilizationHistory[.muse] == previous)
        #expect(!store.supportsPlanUtilizationHistory(for: .muse))
        for readOnly in [false, true] {
            let selection = store.planUtilizationHistorySelection(for: .muse, readOnly: readOnly)
            #expect(selection.accountKey == nil)
            #expect(selection.histories.isEmpty)
        }
        let second = UsageStorePlanUtilizationTests.makeSnapshot(provider: .muse, email: "second@example.test")
        store._setSnapshotForTesting(second, provider: .muse)
        #expect(store.planUtilizationHistory(for: .muse).isEmpty)
        await store.recordPlanUtilizationHistorySample(
            provider: .muse, snapshot: second, now: now.addingTimeInterval(7200))
        #expect(!store.planUtilizationHistory(for: .muse).isEmpty)
        store._setSnapshotForTesting(first, provider: .muse)
        #expect(store.planUtilizationHistory(for: .muse) == (previous?.accounts.values.first ?? []))
    }

    @Test
    func `Muse reset dates require the same known account`() throws {
        let now = Date()
        let first = UsageStorePlanUtilizationTests.makeSnapshot(provider: .muse, email: "first@example.test")
        let cli = try MuseCLIUsage.parse(#"{"schemaVersion":1,"allowance":{"window":{"usedPercent":12}}}"#)
        let dated = UsageSnapshot(
            primary: RateWindow(
                usedPercent: 7,
                windowMinutes: 300,
                resetsAt: now.addingTimeInterval(600),
                resetDescription: nil),
            secondary: nil,
            updatedAt: now,
            identity: first.identity)
        #expect(cli.backfillingResetTimesForProvider(.muse, from: dated).primary?.resetsAt == nil)
        let datedCLI = UsageSnapshot(
            primary: dated.primary, secondary: nil, updatedAt: now, identity: cli.identity)
        #expect(first.backfillingResetTimesForProvider(.muse, from: datedCLI).primary?.resetsAt == nil)
        #expect(cli.backfillingResetTimesForProvider(.muse, from: datedCLI).primary?.resetsAt == nil)
        #expect(first.backfillingResetTimesForProvider(.muse, from: dated).primary?.resetsAt == dated.primary?.resetsAt)
    }

    @Test
    func `v1 CLI preserves quota units and observation time without inventing an email`() throws {
        let snapshot = try MuseCLIUsage.parse(Self.quota, now: Date(timeIntervalSince1970: 1_796_435_100))
        #expect(snapshot.primary?.usedPercent == 17.25)
        #expect(snapshot.primary?.windowMinutes == 300)
        #expect(snapshot.primary?.resetsAt == Date(timeIntervalSince1970: 1_796_452_519))
        #expect(snapshot.secondary?.usedPercent == 90)
        #expect(snapshot.secondary?.windowMinutes == 10080)
        #expect(snapshot.secondary?.resetsAt == Date(timeIntervalSince1970: 1_796_601_600))
        #expect(snapshot.updatedAt == Date(timeIntervalSince1970: 1_796_435_012.227))
        #expect(snapshot.loginMethod(for: .muse) == "Muse Code Max Usage")
        #expect(snapshot.identity?.accountEmail == nil)
        #expect(snapshot.details.first?.rows.map(\.value) == ["Muse Code Max Usage", "17%", "90%"])
        #expect(snapshot.dataConfidence == .exact)
    }

    @Test
    func `an idle window stays absent and zero percent is a measured reading`() throws {
        let now = Date()
        let output = #"{"schemaVersion":1,"allowance":{"weekly":{"usedPercent":0,"resetsAtMs":0}}}"#
        let snapshot = try MuseCLIUsage.parse(output, now: now)
        #expect(snapshot.primary == nil)
        #expect(snapshot.secondary?.usedPercent == 0)
        #expect(snapshot.secondary?.resetsAt == nil)
        #expect(snapshot.updatedAt == now)
        #expect(snapshot.details.first?.rows.map(\.label) == ["Weekly"])
    }

    @Test
    func `explicit durations and percentage bounds match subscription metrics`() throws {
        let body = """
        {"schemaVersion":1,"allowance":{"window":{"usedPercent":250,"windowDurationMins":120},
        "weekly":{"usedPercent":-1}}}
        """
        let snapshot = try MuseCLIUsage.parse(body)
        #expect(snapshot.primary?.windowMinutes == 120)
        #expect(snapshot.primary?.usedPercent == 100)
        #expect(snapshot.secondary?.usedPercent == 0)
        #expect(snapshot.details.first?.rows.first?.label == "2h")
    }

    @Test
    func `future observation time cannot hide later refreshes`() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let snapshot = try MuseCLIUsage.parse(Self.quota, now: now)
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
        #expect(fixture.preflights.value == 2)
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
        #expect(throws: MuseCLIError.malformed) { try MuseCLIUsage.parse(input) }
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
        [ "$MUSE_NO_AUTO_UPDATE" = 1 ] && [ -z "$UNRELATED_VALUE" ] || exit 81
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
            #expect(outcome.attempts.map(\.strategyID) == ["muse.oauth", "muse.cli"])
        }
        #expect(fixture.preflights.value == 2)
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
        #expect(outcome.attempts.map(\.strategyID) == ["muse.oauth", "muse.cli"])
        #expect(fixture.preflights.value == 1)
    }

    @Test(arguments: [
        #"echo '{"schemaVersion":1,"allowance":null,"reason":"server_sent_no_usage"}'"#,
        "echo \"error: unrecognized subcommand 'usage'\" >&2; exit 2",
        #"echo '{"schemaVersion":1,"allowance":null,"reason":"no_usage"}'"#,
    ])
    func `old CLI and absent quota cannot trigger a new grant`(script: String) async throws {
        let fixture = try Fixture(script: script)
        defer { fixture.remove() }
        let result = await fixture.refresh()
        #expect(result.attempts.map(\.strategyID) == ["muse.oauth", "muse.cli"])
        #expect(fixture.preflights.value == 1)
        #expect(throws: MuseCLIError.self) { try result.result.get() }
        let cliOnly = await fixture.refresh(mode: .cli)
        #expect(cliOnly.attempts.map(\.strategyID) == ["muse.cli"])
        #expect(fixture.preflights.value == 1)
    }

    @Test
    func `help runs once per supporting binary and a replacement must advertise usage again`() async throws {
        let fixture = try Fixture(script: "exit 90")
        defer { fixture.remove() }
        let log = fixture.root.appendingPathComponent("calls")
        try fixture.writeScript("""
        echo "$1" >> "$HOME/calls"
        if [ "$1" = --help ]; then echo 'Commands:'; echo '  usage  Show quota'; exit 0; fi
        echo '\(Self.quota)'
        """, advertiseUsage: false)
        for _ in 0..<2 {
            _ = try await fixture.refresh(mode: .cli).result.get()
        }
        try fixture.writeScript("echo \"$1\" >> \"$HOME/calls\"; echo 'Commands:'", advertiseUsage: false)
        for _ in 0..<2 {
            let result = await fixture.refresh(mode: .cli)
            #expect(throws: MuseCLIError.unsupported) { try result.result.get() }
        }
        #expect(try String(contentsOf: log, encoding: .utf8) == "--help\nusage\nusage\n--help\n--help\n")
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
        #expect(fixture.preflights.value == 1)
    }

    @Test
    func `no quota with browser access turned off never retries OAuth`() async throws {
        let fixture =
            try Fixture(script: #"echo '{"schemaVersion":1,"allowance":null,"reason":"server_sent_no_usage"}'"#)
        defer { fixture.remove() }
        let result = await fixture.refresh(cookieSource: .off)
        #expect(throws: MuseCLIError.self) { try result.result.get() }
        #expect(result.attempts.map(\.strategyID) == ["muse.oauth", "muse.cli"])
        #expect(fixture.preflights.value == 1)
    }

    @Test
    func `disabled Keychain and inline logins never use an ambient CLI`() async throws {
        let fixture = try Fixture(script: "exit 9")
        defer { fixture.remove() }
        let disabled = await fixture.refresh(disabled: true)
        #expect(disabled.attempts.map(\.strategyID) == ["muse.oauth"])
        #expect(throws: MuseUsageError.keychainAccessDisabled) { try disabled.result.get() }
        let inline = #"{"providers":{"meta":{"mechanism":"oauth","access_token":"invalid-fixture"}}}"#
        try Data(inline.utf8).write(to: fixture.auth)
        let file = await fixture.refresh()
        #expect(file.attempts.map(\.strategyID) == ["muse.oauth"])
        #expect(throws: MuseUsageError.invalidCredentials) { try file.result.get() }
        #expect(fixture.preflights.value == 0)
    }

    @Test
    func `a silently readable login stays on OAuth without starting the CLI`() async throws {
        let fixture = try Fixture(script: "exit 91")
        defer { fixture.remove() }
        let result = await fixture.refresh(silentRead: true)
        // Stop at a malformed synthetic credential, before OAuth can reach the network.
        #expect(throws: MuseUsageError.invalidCredentials) { try result.result.get() }
        #expect(result.attempts.map(\.strategyID) == ["muse.oauth"])
        #expect(fixture.preflights.value == 1)
        let cli = await fixture.refresh(mode: .cli, silentRead: true)
        #expect(cli.attempts.map(\.strategyID) == ["muse.cli"])
        #expect(fixture.preflights.value == 1)
    }

    @Test(arguments: [ProviderInteraction.background, .userInitiated])
    func `a locked Keychain never starts Muse in Auto`(interaction: ProviderInteraction) async throws {
        let fixture = try Fixture(script: "exit 91")
        defer { fixture.remove() }
        let outcome = await fixture.refresh(interaction: interaction, locked: true)
        #expect(throws: MuseUsageError.keychainUnavailable) { try outcome.result.get() }
        #expect(outcome.attempts.map(\.strategyID) == ["muse.oauth"])
    }

    @Test
    func `missing CLI never turns a manual Auto refresh into another password request`() async throws {
        let fixture = try Fixture(script: "exit 2")
        defer { fixture.remove() }
        try FileManager.default.removeItem(at: fixture.binary)
        let outcome = await fixture.refresh()
        #expect(outcome.attempts.last?.wasAvailable == false)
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
        try fixture.writeScript("/usr/bin/yes x | /usr/bin/head -c 70000")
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
            [ "$MUSE_NO_AUTO_UPDATE" = 1 ] && [ "$MUSE_LOGIN" = 0 ] || exit 82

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
            silentRead: Bool = false,
            locked: Bool = false,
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
            let read: @Sendable ([String: Any]) -> (OSStatus, Data?) = { query in
                if silentRead {
                    #expect(query[kSecUseAuthenticationContext as String] != nil)
                    return (errSecSuccess, Data(#"{"access_token":"invalid-fixture"}"#.utf8))
                }
                Issue.record("Unexpected credential read")
                return (errSecAuthFailed, nil)
            }
            return await KeychainAccessGate.withTaskOverrideForTesting(disabled) {
                await KeychainAccessPreflight.withPartitionCheckOverrideForTesting { _, _, _ in
                    self.preflights.setValue(self.preflights.value + 1)
                    return locked ? .temporarilyUnavailable : silentRead ? .allowed : .interactionRequired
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
