import Foundation
import Testing
@testable import CodexBarCore

struct AlibabaTokenPlanCLISubprocessTests {
    @Test
    func `real Bailian subprocess receives regional arguments and publishes both quota windows`() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("alibaba-token-plan-cli-live-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let argumentsPath = directory.appendingPathComponent("arguments.txt")
        let binary = directory.appendingPathComponent("bl")
        let response = #"{"per5HourPercentage":0.25,"per5HourResetTime":1787000400000,"#
            + #""per1WeekPercentage":0.7,"per1WeekResetTime":1787001180000}"#
        let script = """
        #!/bin/sh
        printf '%s\\n' "$@" >> '\(argumentsPath.path)'
        case "$4" in
          */addon/summary) echo '{"activeCount":2,"totalCredits":20000,"remainingCredits":18766}' ;;
          *) echo '\(response)' ;;
        esac
        """
        try Data(script.utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
        let now = Date(timeIntervalSince1970: 1_787_000_000)

        let snapshot = try await AlibabaTokenPlanCLIUsageFetcher.fetch(
            region: .internationalPersonal,
            environment: ["PATH": directory.path],
            now: now).fetchingAddOn()
        let arguments = try String(contentsOf: argumentsPath, encoding: .utf8)
            .split(separator: "\n")
            .map(String.init)

        let usage = AlibabaTokenPlanCLIUsageFetcher.arguments(region: .internationalPersonal)
        var addOn = usage
        addOn[3] = "zeldaHttp.apikeyMgr./tokenplan/personal/api/v2/addon/summary"
        addOn[5] = #"{"commodityCode":"sfm_tokenplansoloaddon_public_intl"}"#
        #expect(arguments == usage + addOn)
        let window = try #require(snapshot.toUsageSnapshot().extraRateWindows?.first)
        #expect(window.id == "addon")
        #expect(window.window.resetDescription == "1,234 / 20,000 credits used")
        #expect(snapshot.fiveHourUsedPercent == 25)
        #expect(snapshot.fiveHourResetsAt == Date(timeIntervalSince1970: 1_787_000_400))
        #expect(snapshot.weeklyUsedPercent == 70)
        #expect(snapshot.weeklyResetsAt == Date(timeIntervalSince1970: 1_787_001_180))
        #expect(snapshot.updatedAt == now)
    }

    @Test
    func `Personal CLI keeps monthly quota on add-on denial and propagates cancellation during lookup`() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let binary = directory.appendingPathComponent("bl")
        let marker = directory.appendingPathComponent("started")
        let script = """
        #!/bin/sh
        case "$4" in
          */usage) echo '{"per1MonthPercentage":1}' ;;
          */addon/summary)
            echo "$6" > '\(marker.path)'
            if [ -f '\(directory.path)/slow' ]; then exec /bin/sleep 30; fi
            exit 3 ;;
        esac
        """
        try Data(script.utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
        @Sendable func fetch() async throws -> UsageSnapshot {
            try await AlibabaTokenPlanCLIUsageFetcher.fetch(
                region: .chinaMainlandPersonal, environment: ["PATH": directory.path])
                .fetchingAddOn().toUsageSnapshot()
        }
        let snapshot = try await fetch()
        #expect(snapshot.primary?.usedPercent == 100)
        #expect(snapshot.extraRateWindows == nil)
        #expect(try String(contentsOf: marker, encoding: .utf8).contains("sfm_tokenplansoloaddon_public_cn"))
        try FileManager.default.removeItem(at: marker)
        try Data().write(to: directory.appendingPathComponent("slow"))
        let task = Task { try await fetch() }
        for _ in 0..<200 {
            if FileManager.default.fileExists(atPath: marker.path) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        task.cancel()
        #expect(FileManager.default.fileExists(atPath: marker.path))
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test
    func `CLI probe child process never sees ambient secrets`() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("alibaba-token-plan-cli-env-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let dumpPath = directory.appendingPathComponent("bl-environment.txt")
        let binary = directory.appendingPathComponent("bl")
        try Data("#!/bin/sh\n/usr/bin/env > '\(dumpPath.path)'\nexit 1\n".utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)

        do {
            _ = try await AlibabaTokenPlanCLIUsageFetcher.fetch(
                region: .chinaMainland,
                environment: [
                    "PATH": directory.path,
                    "HOME": "/Users/fixture",
                    "AWS_SECRET_ACCESS_KEY": "leaked-secret",
                    "ALIBABA_TOKEN_PLAN_COOKIE": "login_aliyunid_ticket=leaked-cookie",
                ])
            Issue.record("Expected the stub bl to fail after dumping its environment")
        } catch AlibabaTokenPlanCLIUsageError.commandFailed {
            // Expected: the stub exits non-zero after writing its environment dump.
        }

        let dumpData = try Data(contentsOf: dumpPath)
        let dump = try #require(String(data: dumpData, encoding: .utf8))
        #expect(dump.contains("PATH="))
        #expect(dump.contains(directory.path))
        #expect(dump.contains("HOME=/Users/fixture"))
        #expect(!dump.contains("AWS_SECRET_ACCESS_KEY"))
        #expect(!dump.contains("leaked-secret"))
        #expect(!dump.contains("leaked-cookie"))
    }

    @Test
    func `cancelled CLI probe surfaces CancellationError instead of commandFailed`() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("alibaba-token-plan-cli-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let binary = directory.appendingPathComponent("bl")
        try Data("#!/bin/sh\nexec /bin/sleep 30\n".utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)

        let task = Task {
            try await AlibabaTokenPlanCLIUsageFetcher.fetch(
                region: .chinaMainland,
                environment: ["PATH": directory.path])
        }

        try await Task.sleep(for: .milliseconds(100))
        task.cancel()

        await #expect(throws: CancellationError.self) {
            try await task.value
        }
    }

    @Test
    func `Bailian session errors give only Personal users the matching regional login command`() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("alibaba-token-plan-auth-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let binary = directory.appendingPathComponent("bl")
        func failure(_ region: AlibabaTokenPlanAPIRegion, _ stderr: String) async throws -> String {
            let script = """
            #!/bin/sh
            /bin/cat <<'EOF' >&2
            \(stderr)
            EOF
            exit 3
            """
            try Data(script.utf8).write(to: binary)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
            do {
                _ = try await AlibabaTokenPlanCLIUsageFetcher.fetch(
                    region: region,
                    environment: ["PATH": directory.path])
                Issue.record("Expected the fake Bailian command to fail")
                return ""
            } catch let error as AlibabaTokenPlanCLIUsageError {
                return error.localizedDescription
            }
        }

        let expired = #"{"error":{"code":3,"message":"Console session is not logged in or has expired.","#
            + #""hint":"Run 'bl auth login --oauth' to sign in or refresh your console session."}}"#
        let legacy = #"{"error":{"code":3,"message":"No console access token found.","#
            + #""hint":"Run `bl auth login --console`."}}"#
        let unrelated = #"{"error":{"code":1,"message":"Token Plan subscription has expired."}}"#
        let generic = AlibabaTokenPlanCLIUsageError.commandFailed.localizedDescription
        #expect(try await failure(.chinaMainlandPersonal, expired).contains("'bl auth login --oauth'"))
        #expect(try await failure(.internationalPersonal, expired)
            .contains("'bl auth login --oauth --console-site international'"))
        #expect(try await failure(.internationalPersonal, legacy)
            .contains("'bl auth login --console --console-site international'"))
        #expect(try await failure(.chinaMainland, expired) == generic)
        #expect(try await failure(.international, expired) == generic)
        #expect(try await failure(.chinaMainlandPersonal, unrelated) == generic)
    }
}
