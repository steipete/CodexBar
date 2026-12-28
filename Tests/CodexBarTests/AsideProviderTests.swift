import Foundation
import Testing
@testable import CodexBarCore

struct AsideProviderTests {
    @Test
    func `Aside is opt in and uses only the CLI`() throws {
        let provider = try #require(UsageProvider(rawValue: "aside_cli"))
        let descriptor = ProviderDescriptorRegistry.descriptor(for: provider)
        let pluginID = try #require(ProviderInstanceID(rawValue: "aside"))
        #expect(pluginID.firstPartyProvider == nil)
        #expect(!descriptor.metadata.defaultEnabled)
        #expect(descriptor.fetchPlan.sourceModes == [.auto, .cli])
        #expect(descriptor.metadata.browserCookieOrder == nil)
    }

    static let quota = """
    {"plan":{"name":"Pro"},"weekly":{"usedPercent":30,"remainingPercent":70,
    "resetsAt":"2027-01-01T00:00:00.000Z"},"addOnCredits":12}
    """

    @Test(arguments: [ProviderSourceMode.auto, .cli])
    func `weekly usage comes from the CLI and keeps add-ons separate`(mode: ProviderSourceMode) async throws {
        let binary = try Self.fixture("""
        [ -z "$OTHER_SECRET" ] || exit 1
        [ -x "$BROWSER" ] && [ "$BROWSER" -ef ./open ] || exit 1
        case "$*" in
          --help) echo '  usage [options]  Show weekly credits' ;;
          'usage --json') echo '\(Self.quota)' ;;
          *) exit 1 ;;
        esac
        """)
        defer { try? FileManager.default.removeItem(at: binary) }
        let context = ProviderFetchTestFixture.make(
            runtime: .app, sourceMode: mode, env: ["ASIDE_CLI_PATH": binary.path, "OTHER_SECRET": "fixture"])
        let result = try await KeychainAccessGate.withTaskOverrideForTesting(false) {
            try await AsideProviderDescriptor.descriptor.fetch(context: context)
        }
        let snapshot = result.usage
        #expect(result.sourceLabel == "cli")
        #expect(snapshot.primary?.usedPercent == 30)
        #expect(snapshot.primary?.remainingPercent == 70)
        #expect(snapshot.primary?.windowMinutes == 10080)
        #expect(snapshot.primary?.resetsAt == Date(timeIntervalSince1970: 1_798_761_600))
        #expect(snapshot.secondary == nil)
        #expect(snapshot.loginMethod(for: .aside_cli) == "Pro")
        #expect(snapshot.identity?.accountEmail == nil)
        #expect(snapshot.details.flatMap(\.rows).map(\.value) == ["Pro", "12"])
    }

    @Test
    func `a measured zero survives without plan or add-ons`() throws {
        let usage = try AsideCLIUsage.parse("""
        {"weekly":{"usedPercent":0,"remainingPercent":100,"resetsAt":"2027-01-01T00:00:00Z"}}
        """)
        #expect(usage.primary?.remainingPercent == 100)
        #expect(usage.details.isEmpty)
    }

    @Test(arguments: [
        "not json", "{}", #"{"weekly":null}"#,
        quota.replacingOccurrences(of: "30", with: "101"),
        quota.replacingOccurrences(of: "70", with: "30"),
        quota.replacingOccurrences(of: "2027-01-01", with: "unknown"),
        quota.replacingOccurrences(of: "12", with: "-1"),
    ])
    func `invalid snapshots never become a zero reading`(input: String) {
        #expect(throws: AsideCLIError.malformed) { try AsideCLIUsage.parse(input) }
    }

    @Test
    func `a prompt-only CLI never receives usage as a prompt`() async throws {
        let binary = try Self.fixture("""
        [ "$*" = --help ] || exit 1
        echo 'Usage: aside [prompt...]'
        echo '  aside usage [options]'
        """)
        defer { try? FileManager.default.removeItem(at: binary) }
        await #expect(throws: AsideCLIError.unsupported) {
            try await AsideCLIUsage.fetch(binary: binary.path, environment: [:])
        }
    }

    @Test(arguments: [
        "Error: Sign in first: run 'aside login' (or start Aside Browser).",
        "Session expired", "Token expired", "private-fixture",
    ])
    func `CLI failures keep account output private`(message: String) async throws {
        let binary = try Self.fixture("""
        if [ "$*" = --help ]; then echo '  usage [options]'; exit 0; fi
        echo "\(message)" >&2
        exit 1
        """)
        defer { try? FileManager.default.removeItem(at: binary) }
        let expected: AsideCLIError = message == "private-fixture" ? .failed : .signedOut
        await #expect(throws: expected) {
            try await AsideCLIUsage.fetch(binary: binary.path, environment: [:])
        }
    }

    private static func fixture(_ script: String) throws -> URL {
        let binary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
        return binary
    }
}
