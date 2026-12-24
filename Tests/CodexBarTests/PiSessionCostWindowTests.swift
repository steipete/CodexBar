import Foundation
import Testing
@testable import CodexBarCore

/// The menu and the spend overview ask for different periods, and both move on every day. One cache serves them.
@Suite(.serialized)
struct PiSessionCostWindowTests {
    @Test
    func `a shorter period and a new day read no file again`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        try fixture.write("recent", days: [-2])
        try fixture.write("spanning", days: [-40, -3])
        try fixture.write("old", days: [-200])
        #expect(try fixture.scan(days: 365) == .init(tokens: 40, reads: 3))
        #expect(try fixture.scan(days: 30) == .init(tokens: 20, reads: 0))
        #expect(try fixture.scan(days: 365) == .init(tokens: 40, reads: 0))
        for day in 1...3 {
            #expect(try fixture.scan(days: 30, on: day) == .init(tokens: 20, reads: 0))
            #expect(try fixture.scan(days: 365 + day, on: day) == .init(tokens: 40, reads: 0))
        }
    }

    @Test
    func `a longer period reads only files with something to add`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        try fixture.write("recent", days: [-2])
        try fixture.write("spanning", days: [-40, -3])
        try fixture.write("old", days: [-200])
        #expect(try fixture.scan(days: 30) == .init(tokens: 20, reads: 2))
        #expect(try fixture.scan(days: 60) == .init(tokens: 30, reads: 1))
        #expect(try fixture.scan(days: 365) == .init(tokens: 40, reads: 1))
    }

    @Test
    func `a reply dated ahead appears on its day`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        try fixture.write("recent", days: [-2])
        try fixture.write("ahead", days: [-1, 3])
        #expect(try fixture.scan(days: 30) == .init(tokens: 20, reads: 2))
        #expect(try fixture.scan(days: 30, on: 1) == .init(tokens: 20, reads: 0))
        #expect(try fixture.scan(days: 30, on: 3) == .init(tokens: 30, reads: 1))
    }

    @Test
    func `appended replies and deleted files count in both periods`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let growing = try fixture.write("growing", days: [-40, -3])
        let old = try fixture.write("old", days: [-200])
        #expect(try fixture.scan(days: 365) == .init(tokens: 30, reads: 2))
        try fixture.append(to: growing, days: [-1])
        #expect(try fixture.scan(days: 30) == .init(tokens: 20, reads: 1))
        #expect(try fixture.scan(days: 365) == .init(tokens: 40, reads: 0))
        try FileManager.default.removeItem(at: old)
        #expect(try fixture.scan(days: 30) == .init(tokens: 20, reads: 0))
        #expect(try fixture.scan(days: 365) == .init(tokens: 30, reads: 0))
    }

    @Test
    func `an old damaged file does not hold up a shorter period`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        try fixture.write("recent", days: [-2])
        let old = try fixture.write("old", days: [-200])
        #expect(try fixture.scan(days: 365) == .init(tokens: 20, reads: 2))
        try fixture.append(to: old, line: "{broken}\n", modified: -200)
        #expect(try fixture.scan(days: 30).tokens == 10)
        #expect(try fixture.scan(days: 365, isComplete: false).tokens == 10)
        #expect(try fixture.scan(days: 30).tokens == 10)
    }

    @Test
    func `an old reply without a date leaves a shorter period complete`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        try fixture.write("recent", days: [-2])
        let old = try fixture.write("old", days: [-200])
        try fixture.append(
            to: old,
            line: #"{"type":"message","message":{"role":"assistant","provider":"fixture-vendor","model":"m"}}"# + "\n",
            modified: -200)
        #expect(try fixture.scan(days: 365, isComplete: false).tokens == 20)
        #expect(try fixture.scan(days: 30).tokens == 10)
    }

    @Test
    func `a cache from before is read again when the period grows`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        try fixture.write("spanning", days: [-40, -3])
        #expect(try fixture.scan(days: 30) == .init(tokens: 10, reads: 1))
        let url = PiSessionCostCacheIO.cacheFileURL(cacheRoot: fixture.env.cacheRoot)
        var cache = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        cache["files"] = try #require(cache["files"] as? [String: [String: Any]]).mapValues { file in
            file.filter { $0.key != "skippedDays" }
        }
        try JSONSerialization.data(withJSONObject: cache).write(to: url)
        #expect(try fixture.scan(days: 30) == .init(tokens: 10, reads: 0))
        #expect(try fixture.scan(days: 60) == .init(tokens: 20, reads: 1))
    }

    private struct Scan: Equatable {
        var tokens: Int
        var reads: Int
    }

    private struct Fixture {
        let env: CostUsageTestEnvironment
        let today: Date

        init() throws {
            self.env = try CostUsageTestEnvironment()
            self.today = try self.env.makeLocalNoon(year: 2026, month: 9, day: 10)
        }

        func day(_ offset: Int) -> Date {
            Calendar.current.date(byAdding: .day, value: offset, to: self.today)!
        }

        @discardableResult
        func write(_ name: String, days: [Int]) throws -> URL {
            let url = try self.env.writePiSessionFile(
                relativePath: "\(name).jsonl", contents: self.env.jsonl(days.map(self.reply)))
            try self.setModified(url, days.max()!)
            return url
        }

        func append(to url: URL, days: [Int]) throws {
            try self.append(to: url, line: self.env.jsonl(days.map(self.reply)), modified: days.max()!)
        }

        func append(to url: URL, line: String, modified: Int) throws {
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(line.utf8))
            try handle.close()
            try self.setModified(url, modified)
        }

        func scan(days: Int, on offset: Int = 0, isComplete: Bool = true) throws -> Scan {
            let omp = self.env.root.appendingPathComponent("empty-omp", isDirectory: true)
            try FileManager.default.createDirectory(at: omp, withIntermediateDirectories: true)
            let counter = Counter()
            let observer: @Sendable () -> Void = { counter.increment() }
            let result = try PiSessionCostScanner.$sessionParseObserverForTesting.withValue(observer) {
                try PiSessionCostScanner.loadDailyReportResultCancellable(
                    provider: .pi,
                    since: self.day(offset - days + 1),
                    until: self.day(offset),
                    now: self.day(offset),
                    options: .init(
                        piSessionsRoot: self.env.piSessionsRoot,
                        ompSessionsRoot: omp,
                        cacheRoot: self.env.cacheRoot,
                        refreshMinIntervalSeconds: 0,
                        environment: ["HOME": self.env.root.path]),
                    checkCancellation: nil)
            }
            #expect(result.isComplete == isComplete)
            #expect(result.sessions.compactMap(\.totalTokens).reduce(0, +) == result.report.summary?.totalTokens)
            return Scan(tokens: result.report.summary?.totalTokens ?? 0, reads: counter.value)
        }

        private func reply(_ day: Int) -> [String: Any] {
            [
                "type": "message",
                "timestamp": self.env.isoString(for: self.day(day)),
                "message": [
                    "role": "assistant", "provider": "openai-codex", "model": "gpt-5.4",
                    "usage": ["input": 10, "totalTokens": 10],
                ],
            ]
        }

        private func setModified(_ url: URL, _ day: Int) throws {
            try FileManager.default.setAttributes([.modificationDate: self.day(day)], ofItemAtPath: url.path)
        }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        var value: Int {
            self.lock.withLock { self.count }
        }

        func increment() {
            self.lock.withLock { self.count += 1 }
        }
    }
}
