import Foundation
import Testing
@testable import CodexBarCore

extension PiSessionUnfinishedCacheTests {
    @Test
    func `ordinary recovery reparses rejected valid same-inode same-size same-mtime transcript`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let day = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        let stableMtime = Date(timeIntervalSince1970: floor(day.timeIntervalSince1970))
        let originalA = try env.jsonl([Self.entry(env: env, day: day, id: "turn-1", input: 10, output: 10)])
        let rewrittenA = try env.jsonl([Self.entry(env: env, day: day, id: "turn-1", input: 15, output: 10)])
        #expect(originalA.utf8.count == rewrittenA.utf8.count)
        let validB = try env.jsonl([Self.entry(env: env, day: day, id: "turn-2", input: 5, output: 0)])

        let fileA = try env.writePiSessionFile(relativePath: "a-valid.jsonl", contents: originalA)
        let fileB = try env.writePiSessionFile(relativePath: "b-damaged.jsonl", contents: "{\"partial\":")
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileA.path)
        let attrsBefore = try FileManager.default.attributesOfItem(atPath: fileA.path)
        let options = try Self.fixedRootOptions(env: env, calendar: calendar)

        // Warm unfinished cache with valid A (20 tokens) and truncated B.
        let warm = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(1), options: options)
        #expect(!warm.result.isComplete)
        #expect(warm.parses == 2)

        // Rewrite A in place preserving exact inode, size, and mtime, then repair B.
        let handle = try FileHandle(forWritingTo: fileA)
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Data(rewrittenA.utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileA.path)
        let attrsAfter = try FileManager.default.attributesOfItem(atPath: fileA.path)
        #expect(attrsAfter[.systemFileNumber] as? NSNumber == attrsBefore[.systemFileNumber] as? NSNumber)
        #expect(attrsAfter[.size] as? NSNumber == attrsBefore[.size] as? NSNumber)
        #expect(attrsAfter[.modificationDate] as? Date == attrsBefore[.modificationDate] as? Date)
        try validB.write(to: fileB, atomically: true, encoding: .utf8)

        // First ordinary refresh must reject stale A, reparse A fresh, and publish complete totals (25 + 5 = 30).
        let recovered = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(2), options: options)
        #expect(recovered.result.isComplete)
        #expect(recovered.result.report.summary?.totalTokens == 30)
        #expect(FileManager.default.fileExists(
            atPath: PiSessionCostCacheIO.cacheFileURL(cacheRoot: env.cacheRoot).path))
        #expect(!FileManager.default.fileExists(
            atPath: PiSessionCostCacheIO.unfinishedScanURL(cacheRoot: env.cacheRoot).path))

        // Subsequent refresh stays complete with zero reparses.
        let settled = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(3), options: options)
        #expect(settled.result.isComplete)
        #expect(settled.result.report.summary?.totalTokens == 30)
        #expect(settled.parses == 0)
    }

    @Test
    func `ordinary recovery rejects malformed same-inode rewrite and removes stale auxiliary row`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let day = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        let stableMtime = Date(timeIntervalSince1970: floor(day.timeIntervalSince1970))
        let originalA = try env.jsonl([Self.entry(env: env, day: day, id: "turn-1", input: 10, output: 10)])
        let malformedPrefix = "{\"type\":\"message\",\"broken\":\""
        let malformedA = malformedPrefix
            + String(repeating: "x", count: originalA.utf8.count - malformedPrefix.utf8.count - 1) + "\n"
        #expect(originalA.utf8.count == malformedA.utf8.count)
        let validB = try env.jsonl([Self.entry(env: env, day: day, id: "turn-2", input: 5, output: 0)])

        let fileA = try env.writePiSessionFile(relativePath: "a-valid.jsonl", contents: originalA)
        let fileB = try env.writePiSessionFile(relativePath: "b-damaged.jsonl", contents: "{\"partial\":")
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileA.path)
        let options = try Self.fixedRootOptions(env: env, calendar: calendar)

        let warm = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(1), options: options)
        #expect(!warm.result.isComplete)

        let handle = try FileHandle(forWritingTo: fileA)
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Data(malformedA.utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileA.path)
        try validB.write(to: fileB, atomically: true, encoding: .utf8)

        let refresh = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(2), options: options)
        #expect(!refresh.result.isComplete)
        #expect(!FileManager.default.fileExists(
            atPath: PiSessionCostCacheIO.cacheFileURL(cacheRoot: env.cacheRoot).path))
        let canonicalA = fileA.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path
        let pricingKey = Self.currentPricingKey(now: day.addingTimeInterval(2), cacheRoot: env.cacheRoot)
        let remaining = PiSessionCostCacheIO.loadUnfinishedFiles(
            pricingKey: pricingKey, cacheRoot: env.cacheRoot, calendar: calendar)
        #expect(remaining[canonicalA] == nil)
    }

    @Test
    func `lock unavailable reparses borrowed rows instead of returning stale complete totals`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let day = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        let stableMtime = Date(timeIntervalSince1970: floor(day.timeIntervalSince1970))
        let originalA = try env.jsonl([Self.entry(env: env, day: day, id: "turn-1", input: 10, output: 10)])
        let rewrittenValidA = try env.jsonl([Self.entry(env: env, day: day, id: "turn-1", input: 15, output: 10)])
        let malformedPrefix = "{\"type\":\"message\",\"broken\":\""
        let malformedA = malformedPrefix
            + String(repeating: "x", count: originalA.utf8.count - malformedPrefix.utf8.count - 1) + "\n"
        #expect(originalA.utf8.count == rewrittenValidA.utf8.count)
        #expect(originalA.utf8.count == malformedA.utf8.count)
        let validB = try env.jsonl([Self.entry(env: env, day: day, id: "turn-2", input: 5, output: 0)])

        let fileA = try env.writePiSessionFile(relativePath: "a-valid.jsonl", contents: originalA)
        let fileB = try env.writePiSessionFile(relativePath: "b-damaged.jsonl", contents: "{\"partial\":")
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileA.path)
        let options = try Self.fixedRootOptions(env: env, calendar: calendar)

        let warm = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(1), options: options)
        #expect(!warm.result.isComplete)

        // Block the lock file path by replacing it with a directory.
        let lockURL = PiSessionCostCacheIO.unfinishedScanURL(cacheRoot: env.cacheRoot)
            .appendingPathExtension("lock")
        try? FileManager.default.removeItem(at: lockURL)
        try FileManager.default.createDirectory(at: lockURL, withIntermediateDirectories: true)

        // Malformed same-size/same-mtime rewrite + repaired B must stay incomplete (not stale complete).
        let malformedHandle = try FileHandle(forWritingTo: fileA)
        try malformedHandle.seek(toOffset: 0)
        try malformedHandle.write(contentsOf: Data(malformedA.utf8))
        try malformedHandle.close()
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileA.path)
        try validB.write(to: fileB, atomically: true, encoding: .utf8)

        let blockedMalformed = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(2), options: options)
        #expect(!blockedMalformed.result.isComplete)
        #expect(!FileManager.default.fileExists(
            atPath: PiSessionCostCacheIO.cacheFileURL(cacheRoot: env.cacheRoot).path))

        // Valid same-size/same-mtime rewrite with lock blocked must reparse fresh and report new totals (30).
        let validHandle = try FileHandle(forWritingTo: fileA)
        try validHandle.seek(toOffset: 0)
        try validHandle.write(contentsOf: Data(rewrittenValidA.utf8))
        try validHandle.close()
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileA.path)

        let blockedValid = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(3), options: options)
        #expect(blockedValid.result.isComplete)
        #expect(blockedValid.result.report.summary?.totalTokens == 30)
    }

    @Test
    func `first complete save acquires coordination lock from empty cache directory`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let day = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        _ = try Self.writeMessage(env: env, name: "a-readable.jsonl", day: day)
        let options = try Self.fixedRootOptions(env: env, calendar: calendar)
        let unfinishedURL = PiSessionCostCacheIO.unfinishedScanURL(cacheRoot: env.cacheRoot)
        let lockURL = unfinishedURL.appendingPathExtension("lock")

        #expect(!FileManager.default.fileExists(atPath: unfinishedURL.path))
        #expect(!FileManager.default.fileExists(atPath: lockURL.path))

        let result = try Self.countedScan(provider: .pi, since: day, until: day, now: day, options: options)
        #expect(result.result.isComplete)
        #expect(!FileManager.default.fileExists(atPath: unfinishedURL.path))
        #expect(FileManager.default.fileExists(atPath: lockURL.path))
    }

    @Test
    func `30-day fallback after cross-day duplicate append keeps recent reply`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let today = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        func offset(_ days: Int) -> Date { calendar.date(byAdding: .day, value: days, to: today)! }

        let dedupURL = try env.writePiSessionFile(
            relativePath: "a-dedup.jsonl",
            contents: env.jsonl([
                ["type": "session", "id": "session-append-dup"],
                Self.entry(env: env, day: offset(-5), id: "dup-1", input: 10, output: 0),
            ]))
        let oldURL = try env.writePiSessionFile(
            relativePath: "b-old.jsonl",
            contents: env.jsonl([Self.entry(env: env, day: offset(-90), id: "old-1", input: 5, output: 0)]))
        try FileManager.default.setAttributes([.modificationDate: offset(-5)], ofItemAtPath: dedupURL.path)
        try FileManager.default.setAttributes([.modificationDate: offset(-90)], ofItemAtPath: oldURL.path)

        let options = try Self.fixedRootOptions(env: env, calendar: calendar)
        let warm = try Self.countedScan(
            provider: .pi, since: offset(-364), until: today, now: today, options: options)
        #expect(warm.result.isComplete)
        #expect(warm.result.report.summary?.totalTokens == 15)

        // Append a duplicate entry ID dated 90 days ago, then damage the separate old transcript.
        let appendLine = try env.jsonl([
            Self.entry(env: env, day: offset(-90), id: "dup-1", input: 50, output: 0),
        ])
        let handle = try FileHandle(forWritingTo: dedupURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(appendLine.utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: offset(-5)], ofItemAtPath: dedupURL.path)
        try "{broken\n".write(to: oldURL, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: offset(-90)], ofItemAtPath: oldURL.path)

        // 30-day fallback from retained 365-day window must still report the recent 10-token reply.
        let fallback = try Self.countedScan(
            provider: .pi, since: offset(-29), until: today, now: today.addingTimeInterval(1), options: options)
        #expect(fallback.result.isComplete)
        #expect(fallback.result.report.summary?.totalTokens == 10)
    }

    @Test
    func `cancelled refresh waiting on held lock returns promptly without writing cache`() throws {
        final class AtomicFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            func set() { self.lock.withLock { self.value = true } }
            func get() -> Bool { self.lock.withLock { self.value } }
        }
        final class ErrorBox: @unchecked Sendable {
            private let lock = NSLock()
            private var error: Error?
            func set(_ error: Error?) { self.lock.withLock { self.error = error } }
            func get() -> Error? { self.lock.withLock { self.error } }
        }

        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let day = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        let validB = try env.jsonl([Self.entry(env: env, day: day, id: "turn-2", input: 5, output: 0)])
        let validAURL = try Self.writeMessage(env: env, name: "a-valid.jsonl", day: day)
        let canonicalA = validAURL.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path
        let fileB = try env.writePiSessionFile(relativePath: "b-damaged.jsonl", contents: "{\"partial\":")
        let options = try Self.fixedRootOptions(env: env, calendar: calendar)

        let warm = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(1), options: options)
        #expect(!warm.result.isComplete)
        try validB.write(to: fileB, atomically: true, encoding: .utf8)

        let unfinishedURL = PiSessionCostCacheIO.unfinishedScanURL(cacheRoot: env.cacheRoot)
        let lockHeld = DispatchSemaphore(value: 0)
        let releaseLock = DispatchSemaphore(value: 0)
        let holderDone = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            try? PrivateFileWriteLock.withLock(for: unfinishedURL) {
                lockHeld.signal()
                releaseLock.wait()
            }
            holderDone.signal()
        }
        #expect(lockHeld.wait(timeout: .now() + 5) == .success)

        let cancelled = AtomicFlag()
        let errorBox = ErrorBox()
        let hashedBorrowedA = AtomicFlag()
        let refreshDone = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            let observer: @Sendable (String) -> Void = { path in
                if path == canonicalA { hashedBorrowedA.set() }
            }
            do {
                _ = try PiSessionCostCacheIO.$contentSHA256ObserverForTesting.withValue(observer) {
                    try PiSessionCostScanner.loadDailyReportResultCancellable(
                        provider: .pi,
                        since: day,
                        until: day,
                        now: day.addingTimeInterval(2),
                        options: options,
                        checkCancellation: {
                            if cancelled.get() { throw CancellationError() }
                        })
                }
                errorBox.set(nil)
            } catch {
                errorBox.set(error)
            }
            refreshDone.signal()
        }

        // Wait until refresh is blocked on the held lock.
        #expect(refreshDone.wait(timeout: .now() + 0.15) == .timedOut)
        cancelled.set()
        // Must return promptly while lock is STILL held without rereading borrowed transcripts or writing cache.
        #expect(refreshDone.wait(timeout: .now() + 1.0) == .success)
        #expect(errorBox.get() is CancellationError)
        #expect(!hashedBorrowedA.get())
        #expect(!FileManager.default.fileExists(
            atPath: PiSessionCostCacheIO.cacheFileURL(cacheRoot: env.cacheRoot).path))

        releaseLock.signal()
        #expect(holderDone.wait(timeout: .now() + 5) == .success)
        let pricingKey = Self.currentPricingKey(now: day.addingTimeInterval(2), cacheRoot: env.cacheRoot)
        #expect(PiSessionCostCacheIO.loadUnfinishedFiles(
            pricingKey: pricingKey, cacheRoot: env.cacheRoot, calendar: calendar)[canonicalA] != nil)
    }

    @Test
    func `rejected borrowed cleanup does not clobber a newer valid auxiliary snapshot`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let pricingKey = "concurrent-newer-snapshot-v1"
        let url = try env.writePiSessionFile(relativePath: "a.jsonl", contents: "{\"v\":2}\n")
        let path = url.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path
        let newerDigest = try #require(PiSessionCostCacheIO.fileContentSHA256(atPath: path))
        let usage = PiSessionFileUsage(mtimeUnixMs: 1000, size: 8, parsedBytes: 8, fileIdentity: "1:1")
        let staleEntry = PiSessionCostCacheIO.UnfinishedFileEntry(usage: usage, contentSHA256: "stale-sha")
        let newerEntry = PiSessionCostCacheIO.UnfinishedFileEntry(usage: usage, contentSHA256: newerDigest)

        try PiSessionCostCacheIO.updateUnfinishedFiles(
            newlyParsed: [path: newerEntry],
            pricingKey: pricingKey,
            cacheRoot: env.cacheRoot,
            calendar: calendar)

        var candidateCache = PiSessionCostCache()
        candidateCache.pricingKey = pricingKey
        candidateCache.files = [path: usage]
        let outcome = PiSessionCostCacheIO.saveCompleteAndPruneUnfinished(
            cache: candidateCache,
            reusedUnfinished: [path: staleEntry],
            pricingKey: pricingKey,
            cacheRoot: env.cacheRoot,
            calendar: calendar)
        #expect(outcome == .revalidationFailed(rejectedPaths: [path]))
        let remaining = PiSessionCostCacheIO.loadUnfinishedEntries(
            pricingKey: pricingKey, cacheRoot: env.cacheRoot, calendar: calendar)
        #expect(remaining[path] == newerEntry)
    }
}
