import Foundation
import Testing
@testable import CodexBarCore

struct CostUsageForkBaselineReuseTests {
    @Test(arguments: [false, true])
    func `parent appends after the fork preserve completed and in-progress child scans`(
        initiallyComplete: Bool) throws
    {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fixture = try Fixture(env: env)
        var result = try fixture.scan(pass: 0, slice: initiallyComplete ? 0 : 1024)
        let size = result.child.size
        var offset = try #require(result.child.parsedBytes)
        #expect(size > 2048)
        #expect(offset == (initiallyComplete ? size : 1024))
        #expect(result.child.codexForkAccountingState?.inheritedTotals?.input == 100)
        #expect(result.pending == !initiallyComplete)

        // Every pass changes the parent's dependency key, but none changes the inherited counter.
        for pass in 1...6 {
            try fixture.appendParent(input: 100 + pass * 10, second: 30 + pass)
            let oldKey = try #require(result.child.forkBaselineDependencyKey)
            result = try fixture.scan(pass: pass, slice: 1024)
            let renewed = try #require(result.child.forkBaselineDependencyKey)
            #expect(renewed != oldKey)
            let next = try #require(result.child.parsedBytes)
            #expect(next == min(offset + 1024, size))
            #expect(result.child.codexTokenIndexAnchor?.indexedBytes == next)
            #expect(result.child.codexScanComplete == (next == size))
            #expect(result.child.codexForkAccountingState?.inheritedTotals?.input == 100)
            offset = next
        }
        #expect(offset == size)
        #expect(!result.pending)
        #expect(result.child.days[fixture.dayKey]?["gpt-5.4"] == [160, 0, 0])
        #expect(result.report.summary?.totalTokens == 320)
    }

    @Test(arguments: [false, true])
    func `a new parent total at the cutoff invalidates the inherited child counter`(initiallyComplete: Bool) throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fixture = try Fixture(env: env, cutoff: 2)
        let initial = try fixture.scan(pass: 0, slice: initiallyComplete ? 0 : 1024)
        #expect(initial.child.codexForkAccountingState?.inheritedTotals?.input == 100)
        #expect(initial.child.codexScanComplete == initiallyComplete)

        try fixture.appendParent(input: 120, second: 2)
        let refreshed = try fixture.scan(pass: 1, slice: 0)
        #expect(refreshed.child.codexForkAccountingState?.inheritedTotals?.input == 120)
        #expect(refreshed.child.days[fixture.dayKey]?["gpt-5.4"] == [140, 0, 0])
        #expect(refreshed.report.summary?.totalTokens == 260)
        #expect(!refreshed.pending)
    }

    @Test
    func `an unread parent tail cannot certify the cached child baseline`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fixture = try Fixture(env: env)
        let initial = try fixture.scan(pass: 0, slice: 0)
        let before = try #require(initial.child.forkBaselineDependencyKey)
        // The first part of the append has no token event. A late record at the fork
        // timestamp changes the baseline beyond this refresh's 1 KiB allowance.
        try fixture.appendPadding()
        try fixture.appendParent(input: 120, second: 1)
        let partial = try fixture.scan(pass: 1, slice: 1024)
        #expect(partial.pending)
        #expect(partial.child.forkBaselineDependencyKey == before)
        #expect(partial.child.parsedBytes == initial.child.parsedBytes)
        var complete = partial
        for pass in 2...12 where complete.pending {
            complete = try fixture.scan(pass: pass, slice: 1024)
        }
        #expect(complete.child.codexForkAccountingState?.inheritedTotals?.input == 120)
        #expect(complete.child.days[fixture.dayKey]?["gpt-5.4"] == [140, 0, 0])
        #expect(complete.report.summary?.totalTokens == 260)
        #expect(!complete.pending)
    }

    @Test
    func `a resolved fork before the first parent request also retains its progress`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fixture = try Fixture(env: env, cutoff: 0)
        let first = try fixture.scan(pass: 0, slice: 1024)
        let saved = try #require(first.child.codexForkAccountingState)
        #expect(saved.inheritedTotals == nil)
        try fixture.appendParent(input: 110, second: 30)
        let next = try fixture.scan(pass: 1, slice: 1024)
        #expect(next.child.parsedBytes == 2048)
    }

    @Test(arguments: [0, 1024, 4096] as [Int64])
    func `a child waiting for its parent shares deduplication with a copied session`(
        budget: Int64) throws
    {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fixture = try Fixture(env: env)
        let multiplePasses = budget != 0
        let first = try fixture.scan(pass: 0, slice: budget)
        if multiplePasses {
            for _ in 0..<4 {
                try fixture.appendPadding()
            }
        }
        try fixture.appendParent(input: 110, second: 30)
        let folder = fixture.parent.deletingLastPathComponent()
        let child = folder.appendingPathComponent("child.jsonl")
        let copy = folder.appendingPathComponent("copy.jsonl")
        try FileManager.default.copyItem(at: child, to: copy)
        try FileManager.default.setAttributes(
            [.modificationDate: fixture.day.addingTimeInterval(multiplePasses ? -1 : 10)], ofItemAtPath: copy.path)
        try FileManager.default.setAttributes(
            [.modificationDate: fixture.day.addingTimeInterval(-2)], ofItemAtPath: fixture.parent.path)
        var next = first
        for pass in 1...30 where pass == 1 || next.pending {
            next = try fixture.scan(pass: pass, slice: budget)
            #expect((next.report.summary?.totalTokens ?? 0) <= 270)
        }
        #expect(next.report.summary?.totalTokens == 270)
        #expect(!next.pending)
        try FileManager.default.removeItem(at: child)
        let remaining = try fixture.scan(pass: 31, slice: 0)
        #expect(remaining.report.summary?.totalTokens == 270)
    }

    @Test(arguments: [0, 1, 2, 3, 4])
    func `a live copy survives removal of the former owner during indexing`(phase: Int) throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let earlyToken = phase >= 3
        let limit = phase == 0 || earlyToken ? 260 : 270
        let fixture = try Fixture(env: env, earlyToken: earlyToken)
        _ = try fixture.scan(pass: 0, slice: 0)
        let folder = fixture.parent.deletingLastPathComponent()
        let child = folder.appendingPathComponent("child.jsonl")
        let copy = folder.appendingPathComponent("copy.jsonl")
        try FileManager.default.copyItem(at: child, to: copy)
        if phase > 0 {
            try fixture.appendParent(input: 110, second: 30)
            try FileManager.default.setAttributes(
                [.modificationDate: fixture.day.addingTimeInterval(10)], ofItemAtPath: copy.path)
            _ = try fixture.scan(pass: 1, slice: 1024)
        }
        try FileManager.default.removeItem(at: phase == 2 || phase == 4 ? copy : child)
        let budget: Int64 = phase == 0 ? 0 : 1024
        var remaining = try fixture.scan(pass: 2, slice: budget, timed: phase != 0)
        #expect((remaining.report.summary?.totalTokens ?? 0) <= limit)
        for pass in 3...12 where remaining.pending {
            remaining = try fixture.scan(pass: pass, slice: budget, timed: phase != 0)
            #expect((remaining.report.summary?.totalTokens ?? 0) <= limit)
        }
        #expect(remaining.report.summary?.totalTokens == limit)
        #expect(!remaining.pending)
    }

    private struct Fixture {
        let env: CostUsageTestEnvironment
        let day: Date
        let dayKey: String
        let parent: URL

        init(env: CostUsageTestEnvironment, cutoff: Int = 1, earlyToken: Bool = false) throws {
            let day = try env.makeLocalNoon(year: 2026, month: 9, day: 1)
            self.env = env
            self.day = day
            self.dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day)
            self.parent = try env.writeCodexSessionFile(
                day: day,
                filename: "parent.jsonl",
                contents: env.jsonl([
                    ["type": "session_meta", "timestamp": env.isoString(for: day), "payload": ["id": "parent"]],
                    Self.token(env, day: day, input: 100, second: 1),
                ]))
            let fork = env.isoString(for: day.addingTimeInterval(Double(cutoff)))
            let metadata: [String: Any] = [
                "type": "session_meta", "timestamp": fork,
                "payload": ["id": "child", "forked_from_id": "parent", "timestamp": fork],
            ]
            let rows = (1...16).map { index in
                let date = earlyToken && index == 1 ? day.addingTimeInterval(-2 * 86400) : day
                return Self.token(env, day: date, input: 100 + index * 10, second: 3 + index)
            }
            let child = try env.writeCodexSessionFile(
                day: day, filename: "child.jsonl", contents: env.jsonl([metadata] + rows))
            // Scan the parent first so the initial child prefix already has a resolved baseline.
            try FileManager.default.setAttributes([.modificationDate: day], ofItemAtPath: child.path)
            try FileManager.default.setAttributes(
                [.modificationDate: day.addingTimeInterval(1)], ofItemAtPath: self.parent.path)
        }

        func appendPadding() throws {
            let writer = try FileHandle(forWritingTo: self.parent)
            defer { try? writer.close() }
            try writer.seekToEnd()
            let row = ["type": "padding", "text": String(repeating: "x", count: 3550)]
            try writer.write(contentsOf: Data(self.env.jsonl([row]).utf8))
        }

        func appendParent(input: Int, second: Int) throws {
            let row = Self.token(self.env, day: self.day, input: input, second: second)
            let writer = try FileHandle(forWritingTo: self.parent)
            defer { try? writer.close() }
            try writer.seekToEnd()
            try writer.write(contentsOf: Data(self.env.jsonl([row]).utf8))
            try FileManager.default.setAttributes(
                [.modificationDate: self.day.addingTimeInterval(Double(second))], ofItemAtPath: self.parent.path)
        }

        func scan(pass: Int, slice: Int64, timed: Bool = false) throws
            -> (child: CostUsageFileUsage, pending: Bool, report: CostUsageDailyReport)
        {
            var options = CostUsageScanner.Options(
                codexSessionsRoot: self.env.codexSessionsRoot,
                cacheRoot: self.env.cacheRoot,
                codexTraceDatabaseURL: self.env.root.appendingPathComponent("missing.sqlite"),
                maxCodexSessionFileBytes: slice,
                maxCodexScanBytesPerRefresh: 0)
            options.refreshMinIntervalSeconds = 0
            if timed { options.maxCodexScanDurationPerRefresh = 1 }
            let report = CostUsageScanner.loadDailyReport(
                provider: .codex,
                since: self.day,
                until: self.day,
                now: self.day.addingTimeInterval(Double(60 + pass)),
                options: options)
            let cache = CostUsageStoreAccess.read(cacheRoot: self.env.cacheRoot, home: self.env.codexStoreHome)
            let child = try #require(cache.files.values.first { $0.sessionId == "child" })
            return try (child, #require(cache.codexScanCatchUpPending as Bool?), report)
        }

        private static func token(
            _ env: CostUsageTestEnvironment, day: Date, input: Int, second: Int) -> [String: Any]
        {
            [
                "type": "event_msg", "timestamp": env.isoString(for: day.addingTimeInterval(Double(second))),
                "payload": ["type": "token_count", "info": [
                    "model": "gpt-5.4",
                    "total_token_usage": ["input_tokens": input, "cached_input_tokens": 0, "output_tokens": 0],
                ]],
            ]
        }
    }
}
