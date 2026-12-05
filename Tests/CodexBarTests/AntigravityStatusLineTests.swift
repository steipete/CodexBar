import Foundation
import Testing
@testable import CodexBarCore

struct AntigravityStatusLineTests {
    @Test
    func `captures quota only and preserves observation time on later reads`() throws {
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        let url = AntigravityStatusLine.fileURL(home: env.homeURL)
        let observed = Date(timeIntervalSince1970: 1_800_000_000)
        let event = Data(#"""
        {"email":"private@example.test","transcript_path":"/private/session","agent":{"name":"private"},
         "quota":{"gemini-session":{"remaining_fraction":0.25,"reset_in_seconds":600},
                  "gemini-weekly":{"remaining_fraction":0,"reset_time":"2027-01-21T12:00:00.123Z"},
                  "3p-weekly":{"remaining_fraction":1},
                  "other-weekly":{"disabled":true,"remaining_fraction":0.1},
                  "invalid-weekly":{"remaining_fraction":1.2},
                  "credits":{"remaining_amount":7}}}
        """#.utf8)
        try AntigravityStatusLine.capture(event, at: observed, to: url)
        let disk = try String(contentsOf: url, encoding: .utf8)
        #expect(!disk.contains("private"))
        #expect(!disk.contains("transcript"))
        #expect(!disk.contains("agent"))
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)

        let usage = try AntigravityStatusLine.read(from: url).usage()
        #expect(usage.updatedAt == observed)
        let windows = try #require(usage.extraRateWindows)
        #expect(windows.count == 3)
        let session = try #require(windows.first { $0.id.hasSuffix("gemini-session") })
        #expect(session.window.remainingPercent == 25)
        #expect(session.window.resetsAt == observed.addingTimeInterval(600))
        let weekly = try #require(windows.first { $0.id.hasSuffix("gemini-weekly") })
        #expect(weekly.window.remainingPercent == 0)
        #expect(weekly.window.resetsAt != nil)
        #expect(usage.secondary?.remainingPercent == 100)
        #expect(usage.details.first?.rows.first?.usageValue == 7)
    }

    @Test
    func `epoch resets are unknown in both official events and existing snapshots`() throws {
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        let url = AntigravityStatusLine.fileURL(home: env.homeURL)
        let observed = Date(timeIntervalSince1970: 1_800_000_000)
        let event = Data(#"""
        {"quota":{"3p-5h":{"remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z","reset_in_seconds":0},
                  "3p-weekly":{"remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z","reset_in_seconds":600}}}
        """#.utf8)
        try AntigravityStatusLine.capture(event, at: observed, to: url)
        let captured = try AntigravityStatusLine.read(from: url)
        #expect(try #require(captured.quota["3p-5h"]).reset == nil)
        #expect(captured.quota["3p-weekly"]?.reset == observed.addingTimeInterval(600))

        let old = AntigravityStatusLine.Snapshot(capturedAt: observed, quota: [
            "3p-5h": .init(fraction: 1, amount: nil, reset: Date(timeIntervalSince1970: 0)),
        ])
        try JSONEncoder().encode(old).write(to: url)
        let usage = try AntigravityStatusLine.read(from: url).usage()
        let window = try #require(usage.extraRateWindows?.first?.window)
        #expect(window.remainingPercent == 100)
        #expect(window.resetsAt == nil)
        #expect(usage.updatedAt == observed)
    }

    @Test
    func `empty malformed stale and duplicate events preserve the last valid capture`() throws {
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        let url = AntigravityStatusLine.fileURL(home: env.homeURL)
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let quota = Data(#"{"quota":{"gemini-weekly":{"remaining_fraction":0.5}}}"#.utf8)
        try AntigravityStatusLine.capture(quota, at: t, to: url)
        for raw in ["{}", #"{"quota":{}}"#, #"{"quota":{"gemini-weekly":{"disabled":true}}}"#] {
            try AntigravityStatusLine.capture(Data(raw.utf8), at: t.addingTimeInterval(120), to: url)
        }
        #expect(throws: (any Error).self) {
            try AntigravityStatusLine.capture(Data("{".utf8), at: t.addingTimeInterval(120), to: url)
        }
        try AntigravityStatusLine.capture(quota, at: t.addingTimeInterval(1), to: url)
        try AntigravityStatusLine.capture(quota, at: t.addingTimeInterval(-90), to: url)
        #expect(try AntigravityStatusLine.read(from: url).capturedAt == t)
        try AntigravityStatusLine.capture(quota, at: t.addingTimeInterval(60), to: url)
        #expect(try AntigravityStatusLine.read(from: url).capturedAt == t.addingTimeInterval(60))
        let replacement = Data(#"{"quota":{"credits":{"remaining_amount":0}}}"#.utf8)
        try AntigravityStatusLine.capture(replacement, at: t.addingTimeInterval(61), to: url)
        let usage = try AntigravityStatusLine.read(from: url).usage()
        #expect(usage.primary == nil)
        #expect(usage.extraRateWindows?.isEmpty != false)
        #expect(usage.details.first?.rows.first?.usageValue == 0)
    }
}
