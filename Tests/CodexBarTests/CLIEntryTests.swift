import CodexBarCore
import Commander
import Foundation
import XCTest
@testable import CodexBarCLI

final class CLIEntryTests: XCTestCase {
    func test_effectiveArgvDefaultsToUsage() {
        XCTAssertEqual(CodexBarCLI.effectiveArgv([]), ["usage"])
        XCTAssertEqual(CodexBarCLI.effectiveArgv(["--json"]), ["usage", "--json"])
        XCTAssertEqual(CodexBarCLI.effectiveArgv(["usage", "--json"]), ["usage", "--json"])
    }

    func test_rootHelpAdvertisesDashboardSnapshotCommand() {
        let help = CodexBarCLI.rootHelp(version: "0.0.0")

        XCTAssertTrue(help.contains("codexbar dashboard [--pretty] [--timeout <seconds>] [--output <path>]"))
    }

    func test_dashboardCommandIsRegisteredAndParsesOptions() throws {
        let program = Program(descriptors: CodexBarCLI.commandDescriptors())
        let invocation = try program.resolve(
            arguments: ["dashboard", "--pretty", "--timeout", "45", "--output", "/tmp/snapshot.json", "--no-cost"])

        XCTAssertEqual(invocation.path, ["dashboard"])
        XCTAssertTrue(invocation.parsedValues.flags.contains("pretty"))
        XCTAssertTrue(invocation.parsedValues.flags.contains("noCost"))
        XCTAssertEqual(invocation.parsedValues.options["timeout"], ["45"])
        XCTAssertEqual(invocation.parsedValues.options["output"], ["/tmp/snapshot.json"])
    }

    func test_dashboardAllAccountsDefaultsToPrivateUnlessExplicitlyOverridden() throws {
        let program = Program(descriptors: CodexBarCLI.commandDescriptors())
        let arguments = ["dashboard", "--all-accounts", "--no-cost"]
        let values = try program.resolve(arguments: arguments).parsedValues
        XCTAssertTrue(values.flags.contains("allAccounts"))
        XCTAssertTrue(values.flags.contains("noCost"))
        XCTAssertEqual(CodexBarCLI.decodeDashboardIdentityMode(from: values), DashboardIdentityMode.none)
        for mode in [DashboardIdentityMode.full, .redacted] {
            let explicit = try program.resolve(arguments: arguments + ["--identity", mode.rawValue])
            XCTAssertEqual(CodexBarCLI.decodeDashboardIdentityMode(from: explicit.parsedValues), mode)
        }
        let ordinary = try program.resolve(arguments: ["dashboard"]).parsedValues
        XCTAssertFalse(ordinary.flags.contains("allAccounts"))
        XCTAssertEqual(CodexBarCLI.decodeDashboardIdentityMode(from: ordinary), .full)
    }

    func test_dashboardTimeoutIsBoundedAndCanBeDisabled() {
        XCTAssertEqual(
            CodexBarCLI.decodeDashboardTimeout(from: ParsedValues(positional: [], options: [:], flags: [])),
            30)
        XCTAssertEqual(
            CodexBarCLI.decodeDashboardTimeout(
                from: ParsedValues(positional: [], options: ["timeout": ["0"]], flags: [])),
            0)
        XCTAssertEqual(
            CodexBarCLI.decodeDashboardTimeout(
                from: ParsedValues(positional: [], options: ["timeout": ["86400"]], flags: [])),
            86400)

        for value in ["-1", "nan", "inf", "86401"] {
            XCTAssertNil(CodexBarCLI.decodeDashboardTimeout(
                from: ParsedValues(positional: [], options: ["timeout": [value]], flags: [])))
        }
    }

    func test_dashboardCommanderErrorsStayOffStdout() throws {
        let result = try Self.runCLI(arguments: ["dashboard", "--json"])

        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue(result.stdout.isEmpty)
        XCTAssertFalse(result.stderr.isEmpty)
    }

    func test_costRejectsMalformedDaysInsteadOfUsingSavedPeriod() throws {
        for days in ["banana", "1.5", "99999999999999999999999999999"] {
            let result = try Self.runCLI(
                arguments: ["cost", "--provider", "codex", "--provider-native-only", "--days", days, "--json"],
                environment: ["CODEXBAR_DISABLE_KEYCHAIN_ACCESS": "1"])
            XCTAssertEqual(result.status, 1, days)
            let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: result.stdout) as? [[String: Any]])
            let error = try XCTUnwrap(rows.first?["error"] as? [String: Any])
            XCTAssertEqual(error["kind"] as? String, "args", days)
            XCTAssertEqual(error["message"] as? String, "Error: --days must be an integer.", days)
        }
    }

    /// `Program.resolve` throws before `ParsedValues` (and `resolveUsageOutputPreferences`) exist, so
    /// a genuine parse failure -- an unrecognized option here -- has to go through the argv-level
    /// `CLIOutputPreferences.from(argv:)` bootstrap scanner. Regression test for that scanner not
    /// recognizing `--format toon` and silently falling back to plain stderr text.
    func test_usageCommanderParseFailureWithToonAndJSONRendersTOON() throws {
        let result = try Self.runCLI(arguments: ["usage", "--format", "toon", "--json", "--bogus-flag-xyz"])

        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue(result.stderr.isEmpty)
        let stdout = try XCTUnwrap(String(bytes: result.stdout, encoding: .utf8))
        XCTAssertTrue(stdout.contains("- provider: cli"))
        XCTAssertTrue(stdout.contains("Unknown option --bogus-flag-xyz"))
        XCTAssertFalse(stdout.hasPrefix("[{"), "TOON error output should not fall back to a JSON array literal")
    }

    func test_usageCommanderParseFailureRendersTOONWhenRequested() throws {
        let result = try Self.runCLI(arguments: ["usage", "--bogus-flag-xyz", "--format", "toon"])

        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue(result.stderr.isEmpty)
        let stdout = try XCTUnwrap(String(bytes: result.stdout, encoding: .utf8))
        XCTAssertTrue(stdout.contains("- provider: cli"))
        XCTAssertTrue(stdout.contains("message: Unknown option --bogus-flag-xyz"))
        XCTAssertFalse(stdout.hasPrefix("[{"), "TOON error output should not fall back to a JSON array literal")
        XCTAssertFalse(stdout.contains("\"provider\""), "TOON error output should not contain JSON-quoted keys")
    }

    func test_usageCommanderParseFailureWithEqualsFormatRendersTOON() throws {
        let result = try Self.runCLI(arguments: ["usage", "--bogus-flag-xyz", "--format=toon"])

        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue(result.stderr.isEmpty)
        let stdout = try XCTUnwrap(String(bytes: result.stdout, encoding: .utf8))
        XCTAssertTrue(stdout.contains("Unknown option --bogus-flag-xyz"))
    }

    /// TOON is a `usage`-only contract. Commands whose help promises `text | json` must keep treating
    /// `--format toon` as an unrecognized value -- reporting on stderr as text -- rather than silently
    /// switching to the JSON branch.
    func test_nonUsageCommandsDoNotInheritTOONOutput() throws {
        for command in ["cost", "diagnose", "cache"] {
            let result = try Self.runCLI(arguments: [command, "--format", "toon", "--bogus-flag-xyz"])

            XCTAssertNotEqual(result.status, 0, "\(command) should still fail on an unknown option")
            XCTAssertTrue(result.stdout.isEmpty, "\(command) must not emit a structured payload on stdout")
            let stderr = try XCTUnwrap(String(bytes: result.stderr, encoding: .utf8))
            XCTAssertTrue(
                stderr.contains("Unknown option --bogus-flag-xyz"),
                "\(command) should report the parse failure as text on stderr")
        }
    }

    func test_dashboardCommandPrintsOneSnapshotAndExits() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-dashboard-command-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        var config = CodexBarConfig.makeDefault()
        config.providers = config.providers.map { provider in
            var disabled = provider
            disabled.enabled = false
            return disabled
        }
        let configURL = root.appendingPathComponent("config.json")
        try CodexBarConfigStore(fileURL: configURL).save(config)

        let result = try Self.runCLI(
            arguments: ["dashboard"],
            environment: [CodexBarConfigStore.pathEnvironmentKey: configURL.path])
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stdout.last, 0x0A)

        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: result.stdout) as? [String: Any])
        XCTAssertEqual(object["schemaVersion"] as? Int, 1)
        let providers = try XCTUnwrap(object["providers"] as? [[String: Any]])
        XCTAssertTrue(providers.isEmpty)
        let host = try XCTUnwrap(object["host"] as? [String: Any])
        XCTAssertEqual(host["refreshIntervalSeconds"] as? Int, 0)
    }

    func test_dashboardOutputWritesSnapshotFileAndKeepsStdoutSilent() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-dashboard-output-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        var config = CodexBarConfig.makeDefault()
        config.providers = config.providers.map { provider in
            var disabled = provider
            disabled.enabled = false
            return disabled
        }
        let configURL = root.appendingPathComponent("config.json")
        try CodexBarConfigStore(fileURL: configURL).save(config)

        let snapshotURL = root.appendingPathComponent("snapshot.json")
        // Pre-existing content must be atomically replaced, not appended to.
        try Data("stale".utf8).write(to: snapshotURL)

        let result = try Self.runCLI(
            arguments: ["dashboard", "--output", snapshotURL.path],
            environment: [CodexBarConfigStore.pathEnvironmentKey: configURL.path])
        XCTAssertEqual(result.status, 0)
        XCTAssertTrue(result.stdout.isEmpty)

        let written = try Data(contentsOf: snapshotURL)
        XCTAssertEqual(written.last, 0x0A)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: written) as? [String: Any])
        XCTAssertEqual(object["schemaVersion"] as? Int, 1)

        let attributes = try FileManager.default.attributesOfItem(atPath: snapshotURL.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.uint16Value, 0o644)

        // The staged temp file must not survive a successful publish.
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: root.path)
            .filter { $0.contains("codexbar-dashboard-") }
        XCTAssertEqual(leftovers, [])
    }

    func test_dashboardOutputRejectsEmptyPathAsArgsError() throws {
        let result = try Self.runCLI(arguments: ["dashboard", "--output", ""])

        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue(result.stdout.isEmpty)
        let stderrText = try XCTUnwrap(String(bytes: result.stderr, encoding: .utf8))
        XCTAssertTrue(stderrText.contains("--output requires a non-empty file path."))
    }

    func test_dashboardAtomicWriteFailsWhenDirectoryIsMissing() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-missing-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("snapshot.json")

        XCTAssertThrowsError(
            try CodexBarCLI.writeDashboardSnapshotAtomically(Data("{}".utf8), toPath: missing.path))
        { error in
            XCTAssertTrue(error.localizedDescription.contains("does not exist"))
        }
    }

    func test_dashboardAtomicWriteReplacesExistingFile() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-atomic-write-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let target = root.appendingPathComponent("snapshot.json")
        try Data("old".utf8).write(to: target)

        try CodexBarCLI.writeDashboardSnapshotAtomically(Data("new".utf8), toPath: target.path)

        XCTAssertEqual(try Data(contentsOf: target), Data("new".utf8))
        let attributes = try FileManager.default.attributesOfItem(atPath: target.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.uint16Value, 0o644)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["snapshot.json"])
    }

    func test_decodesFormatFromOptionsAndFlags() {
        let jsonOption = ParsedValues(positional: [], options: ["format": ["json"]], flags: [])
        XCTAssertEqual(CLIOutputPreferences.from(values: jsonOption).format, .json)

        let jsonFlag = ParsedValues(positional: [], options: [:], flags: ["json"])
        XCTAssertEqual(CLIOutputPreferences.from(values: jsonFlag).format, .json)

        let textDefault = ParsedValues(positional: [], options: [:], flags: [])
        XCTAssertEqual(CLIOutputPreferences.from(values: textDefault).format, .text)
    }

    func test_providerSelectionPrefersOverride() throws {
        let selection = try CodexBarCLI.providerSelection(rawOverride: "codex", enabled: [.claude, .gemini])
        XCTAssertEqual(selection.asList, [.codex])
    }

    func test_normalizeVersionExtractsNumeric() {
        XCTAssertEqual(CodexBarCLI.normalizeVersion(raw: "codex 1.2.3 (build 4)"), "1.2.3")
        XCTAssertEqual(CodexBarCLI.normalizeVersion(raw: "  v2.0  "), "2.0")
    }

    func test_makeHeaderIncludesVersionWhenAvailable() {
        let header = CodexBarCLI.makeHeader(provider: .codex, version: "1.2.3", source: "cli")
        XCTAssertTrue(header.contains("Codex"))
        XCTAssertTrue(header.contains("1.2.3"))
        XCTAssertTrue(header.contains("cli"))
    }

    func test_cliVersionFallsBackToContainingAppBundle() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-cli-version-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let appURL = root.appendingPathComponent("CodexBar.app", isDirectory: true)
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        let helpersURL = contentsURL.appendingPathComponent("Helpers", isDirectory: true)
        try FileManager.default.createDirectory(at: helpersURL, withIntermediateDirectories: true)

        let infoURL = contentsURL.appendingPathComponent("Info.plist")
        let plist: [String: Any] = ["CFBundleShortVersionString": "9.8.7"]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: infoURL)

        let helperURL = helpersURL.appendingPathComponent("CodexBarCLI")
        try Data().write(to: helperURL)

        XCTAssertEqual(CodexBarCLI.containingAppVersion(for: helperURL), "9.8.7")
    }

    func test_containingAppVersionTerminatesOutsideAppBundle() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-cli-version-noapp-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let binURL = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binURL, withIntermediateDirectories: true)
        let executableURL = binURL.appendingPathComponent("CodexBarCLI")
        try Data().write(to: executableURL)

        XCTAssertNil(CodexBarCLI.containingAppVersion(for: executableURL))
        XCTAssertNil(CodexBarCLI.containingAppVersion(for: URL(fileURLWithPath: "/")))
    }

    func test_nextAncestorRejectsNonDecreasingParents() {
        let current = URL(fileURLWithPath: "/synthetic/current")
        let candidates = [
            URL(fileURLWithPath: "/distinct/sibling"),
            URL(fileURLWithPath: "/synthetic/current/child"),
        ]

        for candidate in candidates {
            var calls = 0
            let ancestor = CodexBarCLI.nextAncestor(from: current) { _ in
                calls += 1
                return candidate
            }

            XCTAssertNil(ancestor)
            XCTAssertEqual(calls, 1)
        }
    }

    func test_cliVersionFollowsSymlinkedHelper() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-cli-version-symlink-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let appURL = root.appendingPathComponent("CodexBar.app", isDirectory: true)
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        let helpersURL = contentsURL.appendingPathComponent("Helpers", isDirectory: true)
        let binURL = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: helpersURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: binURL, withIntermediateDirectories: true)

        let infoURL = contentsURL.appendingPathComponent("Info.plist")
        let plist: [String: Any] = ["CFBundleShortVersionString": "2.4.6"]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: infoURL)

        let helperURL = helpersURL.appendingPathComponent("CodexBarCLI")
        try Data().write(to: helperURL)

        let symlinkURL = binURL.appendingPathComponent("codexbar")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: helperURL)

        XCTAssertEqual(CodexBarCLI.currentVersion(bundleVersion: nil, executablePath: symlinkURL.path), "2.4.6")
    }

    func test_cliVersionFallsBackToAdjacentVersionFile() throws {
        try self.expectAdjacentVersionFile(raw: "v3.2.1\n", expected: "3.2.1")
        try self.expectAdjacentVersionFile(raw: "3.2.2\n", expected: "3.2.2")
        try self.expectAdjacentVersionFile(raw: "version-3.2.3\n", expected: "version-3.2.3")
    }

    func test_cliVersionFindsAdjacentVersionWhenInvokedViaRelativePathAndSymlink() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-cli-version-invocation-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let installURL = root.appendingPathComponent("install/bin", isDirectory: true)
        let linksURL = root.appendingPathComponent("links", isDirectory: true)
        let workingDirectoryURL = root.appendingPathComponent("work", isDirectory: true)
        try FileManager.default.createDirectory(at: installURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: linksURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workingDirectoryURL, withIntermediateDirectories: true)

        let executableURL = installURL.appendingPathComponent("CodexBarCLI")
        try FileManager.default.copyItem(
            at: TestBuildProducts.executableURL(named: "CodexBarCLI"), to: executableURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executableURL.path)
        try "8.7.6\n".write(
            to: installURL.appendingPathComponent("VERSION"),
            atomically: false,
            encoding: .utf8)

        XCTAssertEqual(
            try Self.runVersionCommand(
                executableURL: executableURL,
                argv0: "install/bin/CodexBarCLI",
                currentDirectoryURL: workingDirectoryURL),
            "CodexBar 8.7.6\n")

        let symlinkURL = linksURL.appendingPathComponent("codexbar")
        try FileManager.default.createSymbolicLink(
            atPath: symlinkURL.path,
            withDestinationPath: "../install/bin/CodexBarCLI")
        XCTAssertEqual(
            try Self.runVersionCommand(
                executableURL: symlinkURL,
                argv0: "codexbar",
                currentDirectoryURL: workingDirectoryURL),
            "CodexBar 8.7.6\n")
    }

    func test_cliVersionPrefersAdjacentVersionOverStandaloneBundleName() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-cli-version-bundle-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let binURL = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binURL, withIntermediateDirectories: true)

        let helperURL = binURL.appendingPathComponent("CodexBarCLI")
        try Data().write(to: helperURL)
        try "4.5.6\n".write(
            to: binURL.appendingPathComponent("VERSION"),
            atomically: false,
            encoding: .utf8)

        XCTAssertEqual(
            CodexBarCLI.currentVersion(bundleVersion: "CodexBar", executablePath: helperURL.path),
            "4.5.6")
    }

    private func expectAdjacentVersionFile(raw: String, expected: String) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-cli-version-file-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let binURL = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binURL, withIntermediateDirectories: true)

        let helperURL = binURL.appendingPathComponent("CodexBarCLI")
        try Data().write(to: helperURL)
        try raw.write(
            to: binURL.appendingPathComponent("VERSION"),
            atomically: false,
            encoding: .utf8)

        XCTAssertEqual(CodexBarCLI.currentVersion(bundleVersion: nil, executablePath: helperURL.path), expected)
    }

    private static func runVersionCommand(
        executableURL: URL,
        argv0: String,
        currentDirectoryURL: URL) throws -> String
    {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [
            "-c",
            "exec -a \"$1\" \"$2\" --version",
            "codexbar-version-test",
            argv0,
            executableURL.path,
        ]
        process.currentDirectoryURL = currentDirectoryURL
        // Spawned CLI binaries match no test-process name pattern; make the
        // keychain suppression explicit instead of relying on env inheritance.
        process.environment = ProcessInfo.processInfo.environment.merging(
            ["CODEXBAR_SUPPRESS_TEST_KEYCHAIN_ACCESS": "1"]) { _, new in new }

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        process.waitUntilExit()

        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        let errorOutput = stderr.fileHandleForReading.readDataToEndOfFile()
        guard process.terminationStatus == 0 else {
            let message = String(bytes: errorOutput, encoding: .utf8)
                ?? "CodexBarCLI exited without an error message"
            throw NSError(domain: "CLIEntryTests", code: Int(process.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: message,
            ])
        }
        guard let text = String(bytes: output, encoding: .utf8) else {
            throw NSError(domain: "CLIEntryTests", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "CodexBarCLI produced non-UTF-8 output",
            ])
        }
        return text
    }

    func test_renderOpenAIWebDashboardTextIncludesSummary() {
        let event = CreditEvent(
            date: Date(timeIntervalSince1970: 1_700_000_000),
            service: "codex",
            creditsUsed: 10)
        let snapshot = OpenAIDashboardSnapshot(
            signedInEmail: "user@example.com",
            codeReviewRemainingPercent: 45,
            codeReviewLimit: RateWindow(
                usedPercent: 55,
                windowMinutes: nil,
                resetsAt: Date().addingTimeInterval(3600),
                resetDescription: nil),
            creditEvents: [event],
            dailyBreakdown: [],
            usageBreakdown: [],
            creditsPurchaseURL: nil,
            updatedAt: Date())

        let text = CodexBarCLI.renderOpenAIWebDashboardText(snapshot)

        XCTAssertTrue(text.contains("Web session: user@example.com"))
        XCTAssertTrue(text.contains("Code review: 45% remaining (Resets in "))
        XCTAssertTrue(text.contains("Web history: 1 events"))
    }

    func test_mapsErrorsToExitCodes() {
        XCTAssertEqual(CodexBarCLI.mapError(CodexStatusProbeError.codexNotInstalled), ExitCode(2))
        XCTAssertEqual(CodexBarCLI.mapError(CodexStatusProbeError.timedOut), ExitCode(4))
        XCTAssertEqual(CodexBarCLI.mapError(ClaudeWebFetchStrategyError.timedOut(seconds: 1)), ExitCode(4))
        XCTAssertEqual(CodexBarCLI.mapError(UsageError.noRateLimitsFound), ExitCode(3))
    }

    func test_missingCodexBinaryErrorPayloadUsesInstallGuidance() {
        let payload = CodexBarCLI.makeErrorPayload(CodexStatusProbeError.codexNotInstalled, kind: .provider)

        XCTAssertEqual(payload.code, ExitCode.binaryNotFound.rawValue)
        XCTAssertTrue(payload.message.contains("Codex CLI missing"))
        XCTAssertFalse(payload.message.contains("Codex not running"))
    }

    func test_providerSelectionFallsBackToBothForPrimaryPair() throws {
        let selection = try CodexBarCLI.providerSelection(rawOverride: nil, enabled: [.codex, .claude])
        switch selection {
        case .both:
            break
        default:
            XCTFail("Expected both selection")
        }
    }

    func test_providerSelectionFallsBackToCustomWhenNonPrimary() throws {
        let selection = try CodexBarCLI.providerSelection(rawOverride: nil, enabled: [.codex, .gemini])
        switch selection {
        case let .custom(providers):
            XCTAssertEqual(providers, [.codex, .gemini])
        default:
            XCTFail("Expected custom selection")
        }
    }

    func test_providerSelectionHonorsEmptyEnabledSet() throws {
        let selection = try CodexBarCLI.providerSelection(rawOverride: nil, enabled: [])
        switch selection {
        case let .custom(providers):
            XCTAssertEqual(providers, [])
        default:
            XCTFail("Expected empty custom selection")
        }
    }

    func test_decodesSourceAndTimeoutOptions() throws {
        let signature = CommandSignature.describe(UsageOptions()).flattened()
        let parser = CommandParser(signature: signature)
        let parsed = try parser.parse(arguments: ["--web-timeout", "45", "--source", "oauth"])
        XCTAssertEqual(try CodexBarCLI.decodeWebTimeout(from: parsed), 45)
        XCTAssertEqual(CodexBarCLI.decodeSourceMode(from: parsed), .oauth)

        let parsedWeb = try parser.parse(arguments: ["--web"])
        XCTAssertEqual(CodexBarCLI.decodeSourceMode(from: parsedWeb), .web)
    }

    func test_rejectsUnsafeWebTimeoutOptions() throws {
        for value in ["-1", "nan", "inf", "1e300"] {
            let parsed = ParsedValues(positional: [], options: ["webTimeout": [value]], flags: [])
            XCTAssertThrowsError(try CodexBarCLI.decodeWebTimeout(from: parsed))
        }
    }

    func test_shouldUseColorRespectsFormatAndFlags() {
        XCTAssertFalse(CodexBarCLI.shouldUseColor(noColor: true, format: .text))
        XCTAssertFalse(CodexBarCLI.shouldUseColor(noColor: false, format: .json))
    }

    func test_kiloUsageTextNotesShowFallbackOnlyForAutoResolvedToCLI() {
        XCTAssertEqual(CodexBarCLI.usageTextNotes(
            provider: .kilo,
            sourceMode: .auto,
            resolvedSourceLabel: "cli"), ["Using CLI fallback"])
        XCTAssertTrue(CodexBarCLI.usageTextNotes(
            provider: .kilo,
            sourceMode: .api,
            resolvedSourceLabel: "cli").isEmpty)
        XCTAssertTrue(CodexBarCLI.usageTextNotes(
            provider: .codex,
            sourceMode: .auto,
            resolvedSourceLabel: "cli").isEmpty)
    }

    func test_kiloAutoFallbackSummaryIncludesOrderedAttemptDetails() {
        let attempts = [
            ProviderFetchAttempt(
                strategyID: "kilo.api",
                kind: .apiToken,
                wasAvailable: true,
                errorDescription: "Kilo authentication failed (401/403)."),
            ProviderFetchAttempt(
                strategyID: "kilo.cli",
                kind: .cli,
                wasAvailable: true,
                errorDescription: "Kilo CLI session not found."),
        ]

        let summary = CodexBarCLI.kiloAutoFallbackSummary(
            provider: .kilo,
            sourceMode: .auto,
            attempts: attempts)
        let expected = [
            "Kilo auto fallback attempts: api: Kilo authentication failed (401/403).",
            " -> cli: Kilo CLI session not found.",
        ].joined()

        XCTAssertEqual(summary, expected)
    }

    func test_kiloAutoFallbackSummaryIsNilOutsideKiloAutoFailures() {
        let attempts = [
            ProviderFetchAttempt(
                strategyID: "kilo.api",
                kind: .apiToken,
                wasAvailable: true,
                errorDescription: "example"),
        ]

        XCTAssertNil(CodexBarCLI.kiloAutoFallbackSummary(
            provider: .kilo,
            sourceMode: .api,
            attempts: attempts))
        XCTAssertNil(CodexBarCLI.kiloAutoFallbackSummary(
            provider: .codex,
            sourceMode: .auto,
            attempts: attempts))
    }

    private func expectWebSupport(
        _ condition: @autoclosure () async -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line) async
    {
        let result = await condition()
        XCTAssertTrue(result, file: file, line: line)
    }

    func test_sourceModeRequiresWebSupportIsProviderAware() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mimo-cli-source-mode-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let validMiMoCache = directory.appendingPathComponent("valid.json")
        let invalidMiMoCache = directory.appendingPathComponent("invalid.json")
        let payload: [String: Any] = [
            "sessions_scanned": 1,
            "windows": [
                "today": [:],
                "week": [:],
                "all_time": [:],
            ],
        ]
        try JSONSerialization.data(withJSONObject: payload).write(to: validMiMoCache)
        try Data("{}".utf8).write(to: invalidMiMoCache)

        await self.expectWebSupport(await CodexBarCLI.sourceModeRequiresWebSupport(.web, provider: .kilo))
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(.auto, provider: .codex))
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(.auto, provider: .claude))
        await self.expectWebSupport(await CodexBarCLI.sourceModeRequiresWebSupport(.web, provider: .claude))
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(.auto, provider: .kilo))
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(.auto, provider: .grok))
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(.web, provider: .grok))
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(.auto, provider: .venice))
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(.api, provider: .venice))
        await self.expectWebSupport(await CodexBarCLI.sourceModeRequiresWebSupport(.web, provider: .venice))
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(.auto, provider: .amp))
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(.api, provider: .kilo))
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .auto,
            provider: .opencodego,
            settings: ProviderSettingsSnapshot.make(
                opencodego: .init(
                    cookieSource: .manual,
                    manualCookieHeader: "auth=manual",
                    workspaceID: nil))))
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .web,
            provider: .opencodego,
            settings: ProviderSettingsSnapshot.make(
                opencodego: .init(
                    cookieSource: .manual,
                    manualCookieHeader: "auth=manual",
                    workspaceID: nil))))
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .auto,
            provider: .opencodego,
            settings: ProviderSettingsSnapshot.make(
                opencodego: .init(
                    cookieSource: .auto,
                    manualCookieHeader: nil,
                    workspaceID: nil))))
        await self.expectWebSupport(await CodexBarCLI.sourceModeRequiresWebSupport(
            .web,
            provider: .opencodego,
            settings: ProviderSettingsSnapshot.make(
                opencodego: .init(
                    cookieSource: .auto,
                    manualCookieHeader: nil,
                    workspaceID: nil))))
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .auto,
            provider: .commandcode,
            settings: ProviderSettingsSnapshot.make(
                commandcode: .init(
                    cookieSource: .manual,
                    manualCookieHeader: "session=manual"))))
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .web,
            provider: .commandcode,
            settings: ProviderSettingsSnapshot.make(
                commandcode: .init(
                    cookieSource: .manual,
                    manualCookieHeader: "session=manual"))))
        await self.expectWebSupport(await CodexBarCLI.sourceModeRequiresWebSupport(
            .auto,
            provider: .commandcode,
            settings: ProviderSettingsSnapshot.make(
                commandcode: .init(
                    cookieSource: .auto,
                    manualCookieHeader: nil))))
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .auto,
            provider: .sakana,
            environment: ["SAKANA_COOKIE": "session=manual"]))
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .web,
            provider: .sakana,
            environment: ["SAKANA_COOKIE": "session=manual"]))
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .auto,
            provider: .sakana,
            environment: [:]))
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .web,
            provider: .qoder,
            settings: ProviderSettingsSnapshot.make(
                qoder: .init(
                    cookieSource: .manual,
                    manualCookieHeader: "sid=manual"))))
        await self.expectWebSupport(await CodexBarCLI.sourceModeRequiresWebSupport(
            .web,
            provider: .qoder,
            settings: ProviderSettingsSnapshot.make(
                qoder: .init(
                    cookieSource: .auto,
                    manualCookieHeader: nil))))
        await self.expectWebSupport(await CodexBarCLI.sourceModeRequiresWebSupport(
            .auto,
            provider: .opencode,
            settings: ProviderSettingsSnapshot.make(
                opencode: .init(
                    cookieSource: .manual,
                    manualCookieHeader: "auth=manual",
                    workspaceID: nil))))
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .auto,
            provider: .ollama,
            environment: ["OLLAMA_API_KEY": "ollama-test"]))
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .auto,
            provider: .codex,
            environment: ["OLLAMA_API_KEY": "ollama-test"]))
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .auto,
            provider: .ollama,
            settings: ProviderSettingsSnapshot.make(
                ollama: .init(cookieSource: .off, manualCookieHeader: nil))))
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .auto,
            provider: .kimi,
            environment: ["KIMI_CODE_API_KEY": "kimi-test"]))
        try await self.assertKimiCodeCredentialSourceMode(in: directory)
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .auto,
            provider: .mimo,
            environment: ["MIMO_LOCAL_USAGE_PATH": validMiMoCache.path]))
        await self.expectWebSupport(await CodexBarCLI.sourceModeRequiresWebSupport(
            .web,
            provider: .mimo,
            environment: ["MIMO_LOCAL_USAGE_PATH": validMiMoCache.path]))
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .auto,
            provider: .mimo,
            environment: ["MIMO_LOCAL_USAGE_PATH": invalidMiMoCache.path]))
        await self.expectWebSupport(await CodexBarCLI.sourceModeRequiresWebSupport(
            .auto,
            provider: .mimo,
            environment: ["MIMO_LOCAL_USAGE_PATH": directory.appendingPathComponent("missing.json").path]))
    }

    func test_sourceModeRequiresWebSupportAllowsOllamaManualCookieOnLinuxGate() async {
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .auto,
            provider: .ollama,
            settings: ProviderSettingsSnapshot.make(
                ollama: .init(cookieSource: .manual, manualCookieHeader: "__Secure-session=manual"))))
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .web,
            provider: .ollama,
            settings: ProviderSettingsSnapshot.make(
                ollama: .init(cookieSource: .manual, manualCookieHeader: "__Secure-session=manual"))))
        await self.expectWebSupport(await CodexBarCLI.sourceModeRequiresWebSupport(
            .web,
            provider: .ollama,
            settings: ProviderSettingsSnapshot.make(
                ollama: .init(cookieSource: .manual, manualCookieHeader: "   "))))
    }

    func test_sourceModeRequiresWebSupportAllowsQwenCookiesOnLinuxGate() async {
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .auto,
            provider: .qwencloud,
            environment: ["QWEN_CLOUD_COOKIE": "login_qwencloud_ticket=test"]))
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .web,
            provider: .qwencloud,
            settings: ProviderSettingsSnapshot.make(
                qwenCloud: .init(
                    cookieSource: .manual,
                    manualCookieHeader: "login_qwencloud_ticket=test"))))
        await self.expectWebSupport(await CodexBarCLI.sourceModeRequiresWebSupport(
            .auto,
            provider: .qwencloud,
            environment: [:]))
        await self.expectWebSupport(await CodexBarCLI.sourceModeRequiresWebSupport(
            .web,
            provider: .qwencloud,
            environment: ["QWEN_CLOUD_COOKIE": "login_qwencloud_ticket=test"],
            settings: ProviderSettingsSnapshot.make(
                qwenCloud: .init(cookieSource: .off, manualCookieHeader: nil))))
    }

    private func assertKimiCodeCredentialSourceMode(in directory: URL) async throws {
        let home = directory.appendingPathComponent("kimi-code", isDirectory: true)
        let credentials = home.appendingPathComponent("credentials", isDirectory: true)
        try FileManager.default.createDirectory(at: credentials, withIntermediateDirectories: true)
        let payload: [String: Any] = [
            "access_token": "expired",
            "refresh_token": "refresh",
            "expires_at": Date().addingTimeInterval(-60).timeIntervalSince1970,
        ]
        try JSONSerialization.data(withJSONObject: payload)
            .write(to: credentials.appendingPathComponent("kimi-code.json"))

        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .auto,
            provider: .kimi,
            environment: ["KIMI_CODE_HOME": home.path]))
    }

    func test_sourceModeRequiresWebSupportAllowsFactoryAPIKeyOnLinuxGate() async {
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .auto,
            provider: .factory,
            environment: ["FACTORY_API_KEY": "fk-test"]))
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .cli,
            provider: .factory,
            environment: ["FACTORY_API_KEY": "fk-test"]))
        await self.expectWebSupport(await CodexBarCLI.sourceModeRequiresWebSupport(
            .auto,
            provider: .factory,
            environment: [:]))
        await self.expectWebSupport(await CodexBarCLI.sourceModeRequiresWebSupport(
            .web,
            provider: .factory,
            environment: ["FACTORY_API_KEY": "fk-test"]))
        await self.expectWebSupport(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .api,
            provider: .factory,
            environment: [:]))
    }

    func test_antigravityDiagnoseSerializesTerminalFailureAndLogsSafeCategory() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-antigravity-diagnostics-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let configURL = root.appendingPathComponent("config.json")
        try CodexBarConfigStore(fileURL: configURL).save(CodexBarConfig(providers: [
            ProviderConfig(id: .antigravity, enabled: true, source: .auto),
        ]))
        // An invalid authoritative executable override fails before any subprocess or network access.
        let environment = [
            "HOME": root.path,
            "GEMINI_CLI_HOME": root.appendingPathComponent(".gemini", isDirectory: true).path,
            CodexBarConfigStore.pathEnvironmentKey: configURL.path,
            "ANTIGRAVITY_CLI_PATH": root.appendingPathComponent("missing-agy").path,
        ]
        let result = try Self.runCLI(
            arguments: ["diagnose", "--provider", "antigravity", "--format", "json", "--pretty"],
            environment: environment)
        XCTAssertEqual(result.status, 0)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let diagnostic = try decoder.decode(ProviderDiagnosticExport.self, from: result.stdout)
        XCTAssertEqual(diagnostic.sourceMode, "auto")
        XCTAssertEqual(diagnostic.fetchAttempts.map(\.strategyID), [
            "antigravity.cli-usage", "antigravity.statusline", "antigravity.offline",
        ])
        XCTAssertEqual(diagnostic.fetchAttempts.first?.strategyID, "antigravity.cli-usage")
        XCTAssertEqual(diagnostic.fetchAttempts.first?.outcome, "failed")
        XCTAssertEqual(diagnostic.fetchAttempts.first?.errorCategory, "unknown")
        let usage = try Self.runCLI(
            arguments: ["usage", "--provider", "antigravity", "--source", "cli", "--verbose"],
            environment: environment)
        XCTAssertNotEqual(usage.status, 0)
        let stderr = try XCTUnwrap(String(data: usage.stderr, encoding: .utf8))
        XCTAssertEqual(stderr.components(separatedBy: "Provider fetch failed").count - 1, 1)
        XCTAssertTrue(stderr.contains("antigravity.cli-usage (cli): failed: unknown"))
        let failureLog = stderr.split(separator: "\n").filter { $0.contains("Provider fetch failed") }.joined()
        XCTAssertFalse(failureLog.contains("Antigravity CLI not found"))
    }
}

extension CLIEntryTests {
    func test_allHistoryOnlyDecodesArchivesWithExplicitRefresh() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 30)
        let path = env.codexArchivedSessionsRoot.appendingPathComponent("rollout-fixture.jsonl.zst")
        let text = """
        {"type":"session_meta","payload":{"id":"fixture"}}
        {"type":"event_msg","timestamp":"\(env.isoString(for: day))","payload":{"type":"token_count",\
        "info":{"model":"gpt-5.4","last_token_usage":{"input_tokens":31,"output_tokens":0}}}}

        """
        try CostUsageArchivedRolloutTests.frame(text).write(to: path)
        let args = ["cost", "--provider", "codex", "--provider-native-only", "--period", "all", "--json"]
        for refresh in [false, true] {
            let result = try Self.runCLI(
                arguments: args + (refresh ? ["--refresh"] : []),
                environment: ["CODEX_HOME": env.codexHomeRoot.path, "CODEXBAR_DISABLE_KEYCHAIN_ACCESS": "1"])
            XCTAssertEqual(result.status, 0)
            let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: result.stdout) as? [[String: Any]])
            let days = try XCTUnwrap(rows.first?["daily"] as? [[String: Any]])
            XCTAssertEqual(days.first?["totalTokens"] as? Int ?? 0, refresh ? 31 : 0)
        }
    }

    func test_unknownProviderArgumentsExitWithStructuredErrors() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let configURL = root.appendingPathComponent("config.json")
        try CodexBarConfigStore(fileURL: configURL).save(CodexBarConfig(providers: [
            ProviderConfig(id: .codex, enabled: false),
            ProviderConfig(id: .claude, enabled: false),
        ]))
        let environment = ["CODEXBAR_CONFIG": configURL.path, "CODEXBAR_DISABLE_KEYCHAIN_ACCESS": "1"]
        for command in ["usage", "cost", "diagnose"] {
            let result = try Self.runCLI(
                arguments: [command, "--provider", "not-a-real-provider", "--format", "json"],
                environment: environment)
            XCTAssertEqual(result.status, 1, command)
            let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: result.stdout) as? [[String: Any]])
            let error = try XCTUnwrap(rows.first?["error"] as? [String: Any])
            XCTAssertEqual(error["kind"] as? String, "args", command)
            XCTAssertEqual(error["code"] as? Int, 1, command)
            XCTAssertEqual(error["message"] as? String, "Error: unknown provider 'not-a-real-provider'", command)
        }
        let omitted = try Self.runCLI(arguments: ["usage", "--json"], environment: environment)
        XCTAssertEqual(omitted.status, 0)
        XCTAssertEqual(try XCTUnwrap(String(data: omitted.stdout, encoding: .utf8)).trimmingCharacters(
            in: .whitespacesAndNewlines), "[]")
        for command in ["usage", "cards"] {
            let text = try Self.runCLI(
                arguments: [command, "--provider", "not-a-real-provider"], environment: environment)
            XCTAssertEqual(text.status, 1, command)
            XCTAssertTrue(text.stdout.isEmpty, command)
            XCTAssertEqual(
                String(data: text.stderr, encoding: .utf8),
                "Error: unknown provider 'not-a-real-provider'\n")
        }
    }

    fileprivate static func runCLI(
        arguments: [String],
        environment: [String: String] = [:]) throws -> (status: Int32, stdout: Data, stderr: Data)

    {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let process = Process()
        process.executableURL = TestBuildProducts.executableURL(named: "CodexBarCLI")
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging([
            "HOME": home.path,
            "CFFIXED_USER_HOME": home.path,
            "CODEX_HOME": home.appendingPathComponent(".codex").path,
            "CODEXBAR_CONFIG": home.appendingPathComponent("config.json").path,
            "CODEXBAR_SUPPRESS_TEST_KEYCHAIN_ACCESS": "1",
        ]) { _, override in override }.merging(environment) { _, override in override }

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        process.waitUntilExit()
        return (
            process.terminationStatus,
            stdout.fileHandleForReading.readDataToEndOfFile(),
            stderr.fileHandleForReading.readDataToEndOfFile())
    }
}

extension CodexBarCLI {
    static func sourceModeRequiresWebSupport(
        _ sourceMode: ProviderSourceMode,
        provider: UsageProvider,
        environment: [String: String]? = nil,
        settings: ProviderSettingsSnapshot? = nil) async -> Bool
    {
        let env = environment ?? [:]
        let browserDetection = BrowserDetection(cacheTTL: 0)
        let context = ProviderFetchContext(
            runtime: .cli,
            sourceMode: sourceMode,
            includeCredits: false,
            webTimeout: 1,
            webDebugDumpHTML: false,
            verbose: false,
            env: env,
            settings: settings,
            fetcher: UsageFetcher(environment: env),
            claudeFetcher: ClaudeUsageFetcher(browserDetection: browserDetection),
            browserDetection: browserDetection)
        return await self.sourceModeRequiresWebSupport(provider: provider, context: context)
    }
}

extension CLIEntryTests {
    func test_missingOptionValuesPreserveArgumentExitCodes() throws {
        let cases: [(arguments: [String], expectedStatus: Int32)] = [
            (["usage", "--provider"], 1),
            (["guard", "--provider"], 64),
            (["dashboard", "--output"], 1),
        ]
        for testCase in cases {
            let result = try Self.runCLI(arguments: testCase.arguments)
            XCTAssertEqual(result.status, testCase.expectedStatus)
            XCTAssertTrue(result.stdout.isEmpty)
            let stderr = try XCTUnwrap(String(bytes: result.stderr, encoding: .utf8))
            XCTAssertTrue(stderr.contains("Missing value for option"))
        }
    }
}
