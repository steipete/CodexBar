import Foundation
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct AntigravityQuotaResetParsingTests {
    @Test(arguments: [
        "1970-01-01T00:00:00Z",
        "1970-01-01T00:00:00.000Z",
        "1970-01-01T00:00:00+00:00",
        "0001-01-01T00:00:00Z",
        "0001-01-01T00:00:00.000Z",
        "0",
        "-1",
        "nan",
        "inf",
        "",
        "   ",
    ])
    func `CLI usage report treats epoch zero and non-finite reset times as unknown`(rawResetTime: String) throws {
        let usage = try self.cliUsage(buckets: [
            self.bucket(id: "gemini-5h", remaining: 1.0, cadence: "5h", resetTime: rawResetTime),
            self.bucket(
                id: "gemini-weekly",
                remaining: 0.91,
                cadence: "weekly",
                resetTime: "2026-09-17T18:40:27Z"),
        ])

        let session = try #require(usage.extraRateWindows?.first { $0.id == "antigravity-quota-summary-gemini-5h" })
        #expect(session.window.remainingPercent == 100)
        #expect(session.window.resetsAt == nil)

        let now = Date(timeIntervalSince1970: 1_789_000_000)
        #expect(UsageFormatter.resetLine(for: session.window, style: .countdown, now: now) == nil)
        #expect(UsageFormatter.resetLine(for: session.window, style: .absolute, now: now) == nil)
    }

    @Test(arguments: [
        ("2026-09-17T18:40:27Z", 1_789_670_427.0),
        ("2026-09-17T18:40:27.123Z", 1_789_670_427.123),
        ("2026-09-17T18:40:27.123456Z", 1_789_670_427.123),
        ("2026-09-17T18:40:27.123456789Z", 1_789_670_427.123),
        ("2026-09-17T18:40:27+02:00", 1_789_663_227.0),
        (" 2026-09-17T18:40:27.5Z ", 1_789_670_427.5),
        ("1789670427", 1_789_670_427.0),
    ])
    func `CLI usage report parses fractional ISO8601 and numeric reset timestamps`(
        rawResetTime: String,
        expectedEpoch: Double) throws
    {
        let usage = try self.cliUsage(buckets: [
            self.bucket(id: "gemini-5h", remaining: 0.75, cadence: "5h", resetTime: rawResetTime),
        ])

        let session = try #require(usage.extraRateWindows?.first { $0.id == "antigravity-quota-summary-gemini-5h" })
        let resetsAt = try #require(session.window.resetsAt)
        #expect(abs(resetsAt.timeIntervalSince1970 - expectedEpoch) < 0.002)
    }

    @Test
    func `untouched CLI bucket with epoch reset omits bogus now countdown in CLI and dashboard`() throws {
        let now = try #require(ISO8601DateParser.parse("2026-09-13T00:00:00Z"))
        let usage = try self.cliUsage(buckets: [
            self.bucket(id: "gemini-5h", remaining: 1.0, cadence: "5h", resetTime: "1970-01-01T00:00:00Z"),
            self.bucket(
                id: "gemini-weekly",
                remaining: 0.85,
                cadence: "weekly",
                resetTime: "2026-09-19T12:00:00.250Z"),
            self.bucket(id: "3p-5h", remaining: 1.0, cadence: "5h", resetTime: "1970-01-01T00:00:00Z"),
            self.bucket(id: "3p-weekly", remaining: 1.0, cadence: "weekly", resetTime: "1970-01-01T00:00:00Z"),
        ])

        let semantic = AntigravityProviderDescriptor.descriptor.presentation.semanticWindows(snapshot: usage)
        #expect(semantic.session?.resetsAt == nil)
        let weeklyReset = try #require(semantic.weekly?.resetsAt)
        #expect(abs(weeklyReset.timeIntervalSince1970 - 1_789_819_200.25) < 0.002)

        let text = CLIRenderer.renderText(
            provider: .antigravity,
            snapshot: usage,
            credits: nil,
            context: RenderContext(
                header: "Antigravity (cli)",
                status: nil,
                useColor: false,
                resetStyle: .countdown),
            now: now)
        #expect(!text.contains("Resets now"))
        #expect(!text.contains("Jan 1"))
        #expect(text.contains("Resets in 6d 12h"))

        let payload = DashboardSnapshotBuilder.makeSnapshot(
            usagePayloads: [ProviderPayload(
                provider: .antigravity,
                account: nil,
                version: nil,
                source: "cli",
                status: nil,
                usage: usage,
                credits: nil,
                antigravityPlanInfo: nil,
                openaiDashboard: nil,
                error: nil)],
            costPayloads: [],
            config: CodexBarConfig(providers: []),
            identityMode: .redacted,
            generatedAt: now,
            refreshInterval: 60,
            codexBarVersion: nil)
        let windows = try #require(payload.providers.first?.windows)
        let sessionRow = try #require(windows.first { $0.kind == "antigravity-quota-summary-gemini-5h" })
        let weeklyRow = try #require(windows.first { $0.kind == "antigravity-quota-summary-gemini-weekly" })
        #expect(sessionRow.resetAt == nil)
        #expect(weeklyRow.resetAt == weeklyReset)
    }

    @Test
    func `CLI usage report matches statusLine epoch and fractional reset handling`() throws {
        let observed = try #require(ISO8601DateParser.parse("2026-09-13T00:00:00Z"))
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("antigravity-reset-parity-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("statusline.json")

        let statusLineEvent = Data(#"""
        {
          "quota": {
            "gemini-5h": {"remaining_fraction": 1.0, "reset_time": "1970-01-01T00:00:00Z"},
            "gemini-weekly": {"remaining_fraction": 0.85, "reset_time": "2026-09-19T12:00:00.250Z"}
          }
        }
        """#.utf8)
        try AntigravityStatusLine.capture(statusLineEvent, at: observed, to: file)
        let fromStatusLine = try AntigravityStatusLine.read(from: file).usage(updatedAt: observed)

        let fromCLI = try self.cliUsage(buckets: [
            self.bucket(id: "gemini-5h", remaining: 1.0, cadence: "5h", resetTime: "1970-01-01T00:00:00Z"),
            self.bucket(
                id: "gemini-weekly",
                remaining: 0.85,
                cadence: "weekly",
                resetTime: "2026-09-19T12:00:00.250Z"),
        ])

        let slSession = try #require(fromStatusLine.extraRateWindows?
            .first { $0.id == "antigravity-quota-summary-gemini-5h" })
        let cliSession = try #require(fromCLI.extraRateWindows?
            .first { $0.id == "antigravity-quota-summary-gemini-5h" })
        let slWeekly = try #require(fromStatusLine.extraRateWindows?
            .first { $0.id == "antigravity-quota-summary-gemini-weekly" })
        let cliWeekly = try #require(fromCLI.extraRateWindows?
            .first { $0.id == "antigravity-quota-summary-gemini-weekly" })

        #expect(slSession.window.resetsAt == nil)
        #expect(cliSession.window.resetsAt == nil)
        #expect(slWeekly.window.resetsAt == cliWeekly.window.resetsAt)
    }

    @Test
    func `legacy user status response also strips epoch reset and parses fractional seconds`() throws {
        let json = #"""
        {
          "code": 0,
          "userStatus": {
            "cascadeModelConfigData": {
              "clientModelConfigs": [
                {
                  "label": "Gemini 3 Pro",
                  "modelOrAlias": { "model": "gemini-3-pro" },
                  "quotaInfo": { "remainingFraction": 1.0, "resetTime": "1970-01-01T00:00:00Z" }
                },
                {
                  "label": "Claude Sonnet",
                  "modelOrAlias": { "model": "claude-sonnet" },
                  "quotaInfo": { "remainingFraction": 0.5, "resetTime": "2026-09-19T12:00:00.250Z" }
                }
              ]
            }
          }
        }
        """#
        let usage = try AntigravityStatusProbe.parseUserStatusResponse(Data(json.utf8)).toUsageSnapshot()
        #expect(usage.primary?.resetsAt == nil)
        let secondaryReset = try #require(usage.secondary?.resetsAt)
        #expect(abs(secondaryReset.timeIntervalSince1970 - 1_789_819_200.25) < 0.002)
    }

    private func bucket(
        id: String,
        remaining: Double,
        cadence: String,
        resetTime: String) -> [String: Any]
    {
        [
            "id": id,
            "name": cadence == "5h" ? "Five Hour Limit Remaining" : "Weekly Limit Remaining",
            "window": cadence,
            "remaining_fraction": remaining,
            "reset_time": resetTime,
        ]
    }

    private func cliUsage(buckets: [[String: Any]]) throws -> UsageSnapshot {
        let geminiBuckets = buckets.filter { ($0["id"] as? String)?.hasPrefix("gemini") == true }
        let thirdPartyBuckets = buckets.filter { ($0["id"] as? String)?.hasPrefix("3p") == true }
        var groups: [[String: Any]] = []
        if !geminiBuckets.isEmpty {
            groups.append(["name": "Gemini Models", "buckets": geminiBuckets])
        }
        if !thirdPartyBuckets.isEmpty {
            groups.append(["name": "Claude and GPT models", "buckets": thirdPartyBuckets])
        }
        let report: [String: Any] = [
            "status": "SUCCESS",
            "command": ["name": "usage", "data": ["groups": groups]],
        ]
        let data = try JSONSerialization.data(withJSONObject: report)
        return try AntigravityStatusProbe.parseCLIUsageReport(data).toUsageSnapshot()
    }
}
