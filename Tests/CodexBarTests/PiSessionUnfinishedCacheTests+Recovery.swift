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
        let newerDigest = try #require(try PiSessionCostCacheIO.fileContentSHA256(atPath: path))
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

    @Test
    func `directory at unfinished cache path and sentinel survive complete and empty update`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let day = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        _ = try Self.writeMessage(env: env, name: "a-readable.jsonl", day: day, input: 10, output: 5)
        let options = try Self.fixedRootOptions(env: env, calendar: calendar)

        let unfinishedURL = PiSessionCostCacheIO.unfinishedScanURL(cacheRoot: env.cacheRoot)
        let sentinelURL = unfinishedURL.appendingPathComponent("sentinel.txt", isDirectory: false)
        try FileManager.default.createDirectory(at: unfinishedURL, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: sentinelURL)

        let result = try Self.countedScan(provider: .pi, since: day, until: day, now: day, options: options)
        #expect(result.result.isComplete)
        #expect(result.result.report.summary?.totalTokens == 15)
        #expect(FileManager.default.fileExists(
            atPath: PiSessionCostCacheIO.cacheFileURL(cacheRoot: env.cacheRoot).path))
        var isDir: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: unfinishedURL.path, isDirectory: &isDir))
        #expect(isDir.boolValue)
        #expect(try Data(contentsOf: sentinelURL) == Data("keep".utf8))

        let pricingKey = Self.currentPricingKey(now: day, cacheRoot: env.cacheRoot)
        try PiSessionCostCacheIO.updateUnfinishedFiles(
            newlyParsed: [:],
            invalidatedPaths: ["/nonexistent.jsonl"],
            pricingKey: pricingKey,
            cacheRoot: env.cacheRoot,
            calendar: calendar)
        isDir = false
        #expect(FileManager.default.fileExists(atPath: unfinishedURL.path, isDirectory: &isDir))
        #expect(isDir.boolValue)
        #expect(try Data(contentsOf: sentinelURL) == Data("keep".utf8))
    }

    @Test
    func `partial report validates borrowed row on same-stat rewrite while peer stays truncated`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let day = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        let stableMtime = Date(timeIntervalSince1970: floor(day.timeIntervalSince1970))
        _ = try Self.writeMessage(env: env, name: "0-base.jsonl", day: day, input: 10, output: 0)
        let options = try Self.fixedRootOptions(env: env, calendar: calendar)

        // Seed a usable complete cache (10 tokens).
        let base = try Self.countedScan(provider: .pi, since: day, until: day, now: day, options: options)
        #expect(base.result.isComplete)
        #expect(base.result.report.summary?.totalTokens == 10)

        let originalA = try env.jsonl([Self.entry(env: env, day: day, id: "turn-a", input: 10, output: 10)])
        let rewrittenA = try env.jsonl([Self.entry(env: env, day: day, id: "turn-a", input: 15, output: 10)])
        #expect(originalA.utf8.count == rewrittenA.utf8.count)
        let fileA = try env.writePiSessionFile(relativePath: "a-valid.jsonl", contents: originalA)
        _ = try env.writePiSessionFile(relativePath: "b-damaged.jsonl", contents: "{\"partial\":")
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileA.path)
        let attrsBefore = try FileManager.default.attributesOfItem(atPath: fileA.path)

        // First incomplete refresh stores A (20) in unfinished cache and returns partial 30.
        let warm = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(1), options: options)
        #expect(!warm.result.isComplete)
        #expect(warm.result.report.summary?.totalTokens == 30)

        // Rewrite A from 20 -> 25 preserving exact inode, size, and mtime; leave B truncated.
        let handle = try FileHandle(forWritingTo: fileA)
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Data(rewrittenA.utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileA.path)
        let attrsAfter = try FileManager.default.attributesOfItem(atPath: fileA.path)
        #expect(attrsAfter[.systemFileNumber] as? NSNumber == attrsBefore[.systemFileNumber] as? NSNumber)
        #expect(attrsAfter[.size] as? NSNumber == attrsBefore[.size] as? NSNumber)
        #expect(attrsAfter[.modificationDate] as? Date == attrsBefore[.modificationDate] as? Date)

        let next = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(2), options: options)
        #expect(!next.result.isComplete)
        #expect(next.result.report.summary?.totalTokens == 35)
    }

    @Test
    func `partial report rejects same-stat malformed borrowed row while peer stays truncated`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let day = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        let stableMtime = Date(timeIntervalSince1970: floor(day.timeIntervalSince1970))
        _ = try Self.writeMessage(env: env, name: "0-base.jsonl", day: day, input: 10, output: 0)
        let options = try Self.fixedRootOptions(env: env, calendar: calendar)

        let base = try Self.countedScan(provider: .pi, since: day, until: day, now: day, options: options)
        #expect(base.result.isComplete)
        #expect(base.result.report.summary?.totalTokens == 10)

        let originalA = try env.jsonl([Self.entry(env: env, day: day, id: "turn-a", input: 10, output: 10)])
        let malformedPrefix = "{\"type\":\"message\",\"broken\":\""
        let malformedA = malformedPrefix
            + String(repeating: "x", count: originalA.utf8.count - malformedPrefix.utf8.count - 1) + "\n"
        #expect(originalA.utf8.count == malformedA.utf8.count)
        let fileA = try env.writePiSessionFile(relativePath: "a-valid.jsonl", contents: originalA)
        _ = try env.writePiSessionFile(relativePath: "b-damaged.jsonl", contents: "{\"partial\":")
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileA.path)

        let warm = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(1), options: options)
        #expect(!warm.result.isComplete)
        #expect(warm.result.report.summary?.totalTokens == 30)

        let handle = try FileHandle(forWritingTo: fileA)
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Data(malformedA.utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileA.path)

        let next = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(2), options: options)
        #expect(!next.result.isComplete)
        #expect(next.result.report.summary?.totalTokens == 10)
        let canonicalA = fileA.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path
        let pricingKey = Self.currentPricingKey(now: day.addingTimeInterval(2), cacheRoot: env.cacheRoot)
        #expect(PiSessionCostCacheIO.loadUnfinishedEntries(
            pricingKey: pricingKey, cacheRoot: env.cacheRoot, calendar: calendar)[canonicalA] == nil)
    }

    @Test
    func `stale forced invalidation does not delete newer valid unfinished row saved after repair`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let day = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        let stableMtime = Date(timeIntervalSince1970: floor(day.timeIntervalSince1970))
        let originalA = try env.jsonl([Self.entry(env: env, day: day, id: "turn-a", input: 10, output: 10)])
        let malformedPrefix = "{\"type\":\"message\",\"broken\":\""
        let malformedA = malformedPrefix
            + String(repeating: "x", count: originalA.utf8.count - malformedPrefix.utf8.count - 1) + "\n"
        #expect(originalA.utf8.count == malformedA.utf8.count)
        let repairedA = try env.jsonl([Self.entry(env: env, day: day, id: "turn-a", input: 20, output: 5)])

        let fileA = try env.writePiSessionFile(relativePath: "a-target.jsonl", contents: originalA)
        _ = try Self.writeMessage(env: env, name: "b-pause.jsonl", day: day, input: 5, output: 0)
        _ = try env.writePiSessionFile(relativePath: "c-damaged.jsonl", contents: "{\"partial\":")
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileA.path)
        let canonicalA = fileA.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path
        let options = try Self.fixedRootOptions(env: env, calendar: calendar)

        // Warm unfinished cache with valid A (20), valid B (5), and truncated C.
        let warm = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(1), options: options)
        #expect(!warm.result.isComplete)
        #expect(warm.parses == 3)

        // Corrupt A in place with identical inode, size, and mtime.
        let handle = try FileHandle(forWritingTo: fileA)
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Data(malformedA.utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileA.path)

        let pausedOnB = DispatchSemaphore(value: 0)
        let allowResume = DispatchSemaphore(value: 0)
        let forcedDone = DispatchSemaphore(value: 0)
        let parseCounter = PiBreakdownParseCounter()
        var mutableForced = options
        mutableForced.forceRescan = true
        let forcedOptions = mutableForced

        // Forced refresh rejects damaged A, then pauses while parsing B before updateUnfinishedFiles.
        DispatchQueue.global().async {
            let observer: @Sendable () -> Void = {
                parseCounter.increment()
                if parseCounter.value == 2 {
                    pausedOnB.signal()
                    allowResume.wait()
                }
            }
            _ = try? PiSessionCostScanner.$sessionParseObserverForTesting.withValue(observer) {
                try PiSessionCostScanner.loadDailyReportResultCancellable(
                    provider: .pi,
                    since: day,
                    until: day,
                    now: day.addingTimeInterval(2),
                    options: forcedOptions,
                    checkCancellation: nil)
            }
            forcedDone.signal()
        }

        #expect(pausedOnB.wait(timeout: .now() + 10) == .success)

        // Repair A and let a second incomplete refresh save its valid row (25 tokens).
        try repairedA.write(to: fileA, atomically: true, encoding: .utf8)
        let second = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(3), options: options)
        #expect(!second.result.isComplete)
        let pricingKey = Self.currentPricingKey(now: day.addingTimeInterval(3), cacheRoot: env.cacheRoot)
        let savedAfterRepair = try #require(PiSessionCostCacheIO.loadUnfinishedEntries(
            pricingKey: pricingKey, cacheRoot: env.cacheRoot, calendar: calendar)[canonicalA])

        // Resume older forced refresh: its stale invalidation must NOT delete the newer valid row.
        allowResume.signal()
        #expect(forcedDone.wait(timeout: .now() + 10) == .success)

        let afterResume = PiSessionCostCacheIO.loadUnfinishedEntries(
            pricingKey: pricingKey, cacheRoot: env.cacheRoot, calendar: calendar)[canonicalA]
        #expect(afterResume == savedAfterRepair)

        // Next ordinary refresh reuses repaired A without reparsing it (only C is parsed).
        let followUp = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(4), options: options)
        #expect(!followUp.result.isComplete)
        #expect(followUp.parses == 1)
    }

    @Test
    func `cancellation mid transcript verification aborts promptly and releases lock`() throws {
        final class HashCancelState: @unchecked Sendable {
            private let lock = NSLock()
            private var insideHash = false
            private var checksInsideHash = 0

            func enterHash() {
                self.lock.withLock { self.insideHash = true }
            }

            func check() throws {
                let shouldCancel: Bool = self.lock.withLock {
                    guard self.insideHash else { return false }
                    self.checksInsideHash += 1
                    return self.checksInsideHash >= 3
                }
                if shouldCancel { throw CancellationError() }
            }

            var count: Int {
                self.lock.withLock { self.checksInsideHash }
            }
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
        // Write a ~1.5 MiB multi-line transcript so CostUsageJsonl.scan reads multiple 256 KiB chunks.
        let sampleLine = try env.jsonl([Self.entry(env: env, day: day, id: "turn-1", input: 1, output: 0)])
        let repeats = max(1, (1536 * 1024) / sampleLine.utf8.count)
        let lines = (0..<repeats).map { index in
            sampleLine.replacingOccurrences(of: "\"turn-1\"", with: "\"turn-\(index)\"")
        }.joined()
        let fileA = try env.writePiSessionFile(relativePath: "a-large.jsonl", contents: lines)
        let fileB = try env.writePiSessionFile(relativePath: "b-damaged.jsonl", contents: "{\"partial\":")
        let canonicalA = fileA.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path
        let options = try Self.fixedRootOptions(env: env, calendar: calendar)

        let warm = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(1), options: options)
        #expect(!warm.result.isComplete)
        try env.jsonl([Self.entry(env: env, day: day, id: "turn-b", input: 5, output: 0)])
            .write(to: fileB, atomically: true, encoding: .utf8)

        let state = HashCancelState()
        let errorBox = ErrorBox()
        let observer: @Sendable (String) -> Void = { path in
            if path == canonicalA { state.enterHash() }
        }
        do {
            _ = try PiSessionCostCacheIO.$contentSHA256ObserverForTesting.withValue(observer) {
                try PiSessionCostScanner.loadDailyReportResultCancellable(
                    provider: .pi,
                    since: day,
                    until: day,
                    now: day.addingTimeInterval(2),
                    options: options,
                    checkCancellation: { try state.check() })
            }
            errorBox.set(nil)
        } catch {
            errorBox.set(error)
        }

        #expect(errorBox.get() is CancellationError)
        #expect(state.count == 3)
        #expect(!FileManager.default.fileExists(
            atPath: PiSessionCostCacheIO.cacheFileURL(cacheRoot: env.cacheRoot).path))

        // Lock must be released immediately after abort.
        let unfinishedURL = PiSessionCostCacheIO.unfinishedScanURL(cacheRoot: env.cacheRoot)
        var acquiredLock = false
        try PrivateFileWriteLock.withLock(for: unfinishedURL, wait: false) {
            acquiredLock = true
        }
        #expect(acquiredLock)

        // Also verify updateUnfinishedFiles propagates CancellationError mid-file and releases the lock.
        let updateState = HashCancelState()
        let pricingKey = Self.currentPricingKey(now: day.addingTimeInterval(2), cacheRoot: env.cacheRoot)
        let attrs = try FileManager.default.attributesOfItem(atPath: canonicalA)
        let size = try #require((attrs[.size] as? NSNumber)?.int64Value)
        let mtime = try Int64(#require(attrs[.modificationDate] as? Date).timeIntervalSince1970 * 1000)
        let dev = try #require(attrs[.systemNumber] as? NSNumber)
        let inode = try #require(attrs[.systemFileNumber] as? NSNumber)
        let usage = PiSessionFileUsage(
            mtimeUnixMs: mtime,
            size: size,
            parsedBytes: size,
            fileIdentity: "\(dev):\(inode)")
        let updateObserver: @Sendable (String) -> Void = { path in
            if path == canonicalA { updateState.enterHash() }
        }
        var updateError: Error?
        do {
            try PiSessionCostCacheIO.$contentSHA256ObserverForTesting.withValue(updateObserver) {
                try PiSessionCostCacheIO.updateUnfinishedFiles(
                    newlyParsed: [canonicalA: .init(usage: usage, contentSHA256: "dummy")],
                    pricingKey: pricingKey,
                    cacheRoot: env.cacheRoot,
                    calendar: calendar,
                    checkCancellation: { try updateState.check() })
            }
        } catch {
            updateError = error
        }
        #expect(updateError is CancellationError)
        #expect(updateState.count == 3)
        var reacquiredLock = false
        try PrivateFileWriteLock.withLock(for: unfinishedURL, wait: false) {
            reacquiredLock = true
        }
        #expect(reacquiredLock)
    }

    @Test
    func `ordinary recovery reconciles conflicting complete and unfinished rows with same metadata`() throws {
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
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileA.path)
        let attrsBefore = try FileManager.default.attributesOfItem(atPath: fileA.path)
        let options = try Self.fixedRootOptions(env: env, calendar: calendar)

        // Seed complete cache with A = 20 tokens.
        let baseline = try Self.countedScan(provider: .pi, since: day, until: day, now: day, options: options)
        #expect(baseline.result.isComplete)
        #expect(baseline.result.report.summary?.totalTokens == 20)

        // Rewrite A in place to 25 tokens preserving exact inode, size, and mtime, and add truncated B.
        let handle = try FileHandle(forWritingTo: fileA)
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Data(rewrittenA.utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileA.path)
        let attrsAfter = try FileManager.default.attributesOfItem(atPath: fileA.path)
        #expect(attrsAfter[.systemFileNumber] as? NSNumber == attrsBefore[.systemFileNumber] as? NSNumber)
        #expect(attrsAfter[.size] as? NSNumber == attrsBefore[.size] as? NSNumber)
        #expect(attrsAfter[.modificationDate] as? Date == attrsBefore[.modificationDate] as? Date)
        let fileB = try env.writePiSessionFile(relativePath: "b-damaged.jsonl", contents: "{\"partial\":")

        // Forced refresh sees 25 tokens for A and saves A's validated row in unfinished cache.
        var forced = options
        forced.forceRescan = true
        let forcedScan = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(1), options: forced)
        #expect(!forcedScan.result.isComplete)
        let canonicalA = fileA.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path
        let pricingKey = Self.currentPricingKey(now: day.addingTimeInterval(1), cacheRoot: env.cacheRoot)
        let savedUnfinished = PiSessionCostCacheIO.loadUnfinishedEntries(
            pricingKey: pricingKey, cacheRoot: env.cacheRoot, calendar: calendar)[canonicalA]
        #expect(savedUnfinished != nil)

        // Repair B with 5 tokens. Ordinary refresh past debounce must reconcile A to 25 and publish 30.
        try validB.write(to: fileB, atomically: true, encoding: .utf8)
        let recovered = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(2), options: options)
        #expect(recovered.result.isComplete)
        #expect(recovered.result.report.summary?.totalTokens == 30)
        #expect(!FileManager.default.fileExists(
            atPath: PiSessionCostCacheIO.unfinishedScanURL(cacheRoot: env.cacheRoot).path))

        // Settled complete cache must retain 30 tokens with zero reparses.
        let settled = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(3), options: options)
        #expect(settled.result.isComplete)
        #expect(settled.result.report.summary?.totalTokens == 30)
        #expect(settled.parses == 0)
    }

    @Test
    func `ordinary recovery reparses when conflicting unfinished row also fails disk digest check`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let day = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        let stableMtime = Date(timeIntervalSince1970: floor(day.timeIntervalSince1970))
        let originalA = try env.jsonl([Self.entry(env: env, day: day, id: "turn-1", input: 10, output: 10)])
        let rewrittenA = try env.jsonl([Self.entry(env: env, day: day, id: "turn-1", input: 15, output: 10)])
        let finalA = try env.jsonl([Self.entry(env: env, day: day, id: "turn-1", input: 18, output: 10)])
        #expect(originalA.utf8.count == rewrittenA.utf8.count)
        #expect(originalA.utf8.count == finalA.utf8.count)
        let validB = try env.jsonl([Self.entry(env: env, day: day, id: "turn-2", input: 5, output: 0)])

        let fileA = try env.writePiSessionFile(relativePath: "a-valid.jsonl", contents: originalA)
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileA.path)
        let attrsBefore = try FileManager.default.attributesOfItem(atPath: fileA.path)
        let options = try Self.fixedRootOptions(env: env, calendar: calendar)

        // Seed complete cache with A = 20 tokens.
        let baseline = try Self.countedScan(provider: .pi, since: day, until: day, now: day, options: options)
        #expect(baseline.result.isComplete)
        #expect(baseline.result.report.summary?.totalTokens == 20)

        // First in-place rewrite (20 -> 25) + truncated B + forced refresh saves A = 25 in unfinished cache.
        var handle = try FileHandle(forWritingTo: fileA)
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Data(rewrittenA.utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileA.path)
        let fileB = try env.writePiSessionFile(relativePath: "b-damaged.jsonl", contents: "{\"partial\":")

        var forced = options
        forced.forceRescan = true
        let forcedScan = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(1), options: forced)
        #expect(!forcedScan.result.isComplete)

        // Second in-place rewrite (25 -> 28) preserving exact inode, size, and mtime, then repair B (5 tokens).
        handle = try FileHandle(forWritingTo: fileA)
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Data(finalA.utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileA.path)
        let attrsAfter = try FileManager.default.attributesOfItem(atPath: fileA.path)
        #expect(attrsAfter[.systemFileNumber] as? NSNumber == attrsBefore[.systemFileNumber] as? NSNumber)
        #expect(attrsAfter[.size] as? NSNumber == attrsBefore[.size] as? NSNumber)
        #expect(attrsAfter[.modificationDate] as? Date == attrsBefore[.modificationDate] as? Date)
        try validB.write(to: fileB, atomically: true, encoding: .utf8)

        // Ordinary refresh must detect conflict, fail digest check on 25, reparse A fresh (28), and publish 33.
        let recovered = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(2), options: options)
        #expect(recovered.result.isComplete)
        #expect(recovered.result.report.summary?.totalTokens == 33)
        #expect(!FileManager.default.fileExists(
            atPath: PiSessionCostCacheIO.unfinishedScanURL(cacheRoot: env.cacheRoot).path))
    }

    @Test
    func `stale complete save does not prune newer conflicting unfinished row matching disk`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let pricingKey = "conflict-prune-v1"
        let url = try env.writePiSessionFile(relativePath: "session.jsonl", contents: "{\"tokens\":25}\n")
        let canonical = url.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path
        let attrs = try FileManager.default.attributesOfItem(atPath: canonical)
        let mtime = try Int64(#require(attrs[.modificationDate] as? Date).timeIntervalSince1970 * 1000)
        let size = try #require((attrs[.size] as? NSNumber)?.int64Value)
        let identity = try "\(#require(attrs[.systemNumber] as? NSNumber)):"
            + "\(#require(attrs[.systemFileNumber] as? NSNumber))"
        let diskMatcher: (String, PiSessionFileUsage) -> Bool = { path, entry in
            guard let itemAttrs = try? FileManager.default.attributesOfItem(atPath: path),
                  let device = itemAttrs[.systemNumber] as? NSNumber,
                  let inode = itemAttrs[.systemFileNumber] as? NSNumber,
                  let modDate = itemAttrs[.modificationDate] as? Date,
                  let itemSize = (itemAttrs[.size] as? NSNumber)?.int64Value
            else { return false }
            return entry.fileIdentity == "\(device):\(inode)"
                && entry.mtimeUnixMs == Int64(modDate.timeIntervalSince1970 * 1000)
                && entry.size == itemSize
                && entry.parsedBytes == itemSize
        }

        let staleUsage = PiSessionFileUsage(
            mtimeUnixMs: mtime,
            size: size,
            parsedBytes: size,
            fileIdentity: identity,
            contributions: ["pi": ["2026-09-19": ["m": PiPackedUsage(inputTokens: 20, totalTokens: 20)]]])
        let newerUsage = PiSessionFileUsage(
            mtimeUnixMs: mtime,
            size: size,
            parsedBytes: size,
            fileIdentity: identity,
            contributions: ["pi": ["2026-09-19": ["m": PiPackedUsage(inputTokens: 25, totalTokens: 25)]]])
        let newerDigest = try #require(try PiSessionCostCacheIO.fileContentSHA256(atPath: canonical))
        let newerEntry = PiSessionCostCacheIO.UnfinishedFileEntry(usage: newerUsage, contentSHA256: newerDigest)

        try PiSessionCostCacheIO.updateUnfinishedFiles(
            newlyParsed: [canonical: newerEntry],
            pricingKey: pricingKey,
            cacheRoot: env.cacheRoot,
            calendar: calendar,
            fileMatchesCurrentDisk: diskMatcher)

        var staleCache = PiSessionCostCache()
        staleCache.pricingKey = pricingKey
        staleCache.files = [canonical: staleUsage]
        #expect(PiSessionCostCacheIO.saveCompleteAndPruneUnfinished(
            cache: staleCache,
            reusedUnfinished: [:],
            pricingKey: pricingKey,
            cacheRoot: env.cacheRoot,
            calendar: calendar,
            fileMatchesCurrentDisk: diskMatcher) == .saved)

        // Newer validated unfinished row matching disk must survive stale complete save with same metadata.
        let remaining = PiSessionCostCacheIO.loadUnfinishedEntries(
            pricingKey: pricingKey, cacheRoot: env.cacheRoot, calendar: calendar)
        #expect(remaining[canonical] == newerEntry)
    }

    @Test
    func `fresh complete refresh returns promptly when coordination lock is held`() throws {
        final class ResultBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: PiSessionCostScanner.DailyReportResult?
            private var error: Error?
            func set(_ value: PiSessionCostScanner.DailyReportResult?, error: Error? = nil) {
                self.lock.withLock {
                    self.value = value
                    self.error = error
                }
            }

            func get() -> (PiSessionCostScanner.DailyReportResult?, Error?) {
                self.lock.withLock { (self.value, self.error) }
            }
        }

        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let today = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        let since = try #require(calendar.date(byAdding: .day, value: -29, to: today))
        _ = try Self.writeMessage(env: env, name: "a-fresh.jsonl", day: today, input: 15, output: 10)
        let options = try Self.fixedRootOptions(env: env, calendar: calendar)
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

        let box = ResultBox()
        let refreshDone = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            do {
                let result = try PiSessionCostCacheIO.$lockTimeoutForTesting.withValue(0.05) {
                    try PiSessionCostScanner.loadDailyReportResultCancellable(
                        provider: .pi,
                        since: since,
                        until: today,
                        now: today,
                        options: options,
                        checkCancellation: nil)
                }
                box.set(result)
            } catch {
                box.set(nil, error: error)
            }
            refreshDone.signal()
        }

        let finishedPromptly = refreshDone.wait(timeout: .now() + 0.5) == .success
        #expect(finishedPromptly)
        releaseLock.signal()
        #expect(holderDone.wait(timeout: .now() + 5) == .success)
        if !finishedPromptly {
            #expect(refreshDone.wait(timeout: .now() + 5) == .success)
        }
        let (result, error) = box.get()
        #expect(error == nil)
        #expect(result?.isComplete == true)
        #expect(result?.report.summary?.totalTokens == 25)
    }

    @Test
    func `borrowed refresh times out on held lock and falls back to fresh reads`() throws {
        final class ResultBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: PiSessionCostScanner.DailyReportResult?
            private var error: Error?
            func set(_ value: PiSessionCostScanner.DailyReportResult?, error: Error? = nil) {
                self.lock.withLock {
                    self.value = value
                    self.error = error
                }
            }

            func get() -> (PiSessionCostScanner.DailyReportResult?, Error?) {
                self.lock.withLock { (self.value, self.error) }
            }
        }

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
        let options = try Self.fixedRootOptions(env: env, calendar: calendar)

        // Warm unfinished cache with A = 20 tokens and truncated B.
        let warm = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(1), options: options)
        #expect(!warm.result.isComplete)

        // Rewrite A in place (20 -> 25, same inode/size/mtime) and repair B (5 tokens).
        let handle = try FileHandle(forWritingTo: fileA)
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Data(rewrittenA.utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileA.path)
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

        let box = ResultBox()
        let refreshDone = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            do {
                let result = try PiSessionCostCacheIO.$lockTimeoutForTesting.withValue(0.05) {
                    try PiSessionCostScanner.loadDailyReportResultCancellable(
                        provider: .pi,
                        since: day,
                        until: day,
                        now: day.addingTimeInterval(2),
                        options: options,
                        checkCancellation: nil)
                }
                box.set(result)
            } catch {
                box.set(nil, error: error)
            }
            refreshDone.signal()
        }

        let finishedPromptly = refreshDone.wait(timeout: .now() + 0.5) == .success
        #expect(finishedPromptly)
        releaseLock.signal()
        #expect(holderDone.wait(timeout: .now() + 5) == .success)
        if !finishedPromptly {
            #expect(refreshDone.wait(timeout: .now() + 5) == .success)
        }
        let (result, error) = box.get()
        #expect(error == nil)
        #expect(result?.isComplete == true)
        #expect(result?.report.summary?.totalTokens == 30)
    }

    @Test
    func `wide complete row agrees with narrow unfinished row and prunes auxiliary file`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let today = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        func offset(_ days: Int) -> Date { calendar.date(byAdding: .day, value: days, to: today)! }
        let stableMtime = Date(timeIntervalSince1970: floor(today.timeIntervalSince1970))

        let spanning = try env.writePiSessionFile(
            relativePath: "a-spanning.jsonl",
            contents: env.jsonl([
                Self.entry(env: env, day: offset(-90), id: "old-1", input: 10, output: 0),
                Self.entry(env: env, day: today, id: "new-1", input: 20, output: 0),
            ]))
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: spanning.path)
        let options = try Self.fixedRootOptions(env: env, calendar: calendar)
        let unfinishedURL = PiSessionCostCacheIO.unfinishedScanURL(cacheRoot: env.cacheRoot)

        // Step 1: Run a 30-day incomplete scan so unfinished cache holds a real narrow row for A.
        let fileB = try env.writePiSessionFile(relativePath: "b-damaged.jsonl", contents: "{\"partial\":")
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileB.path)
        let shortFirst = try Self.countedScan(
            provider: .pi, since: offset(-29), until: today, now: today, options: options)
        #expect(!shortFirst.result.isComplete)
        let canonicalA = spanning.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path
        let pricingKey = Self.currentPricingKey(now: today, cacheRoot: env.cacheRoot)
        let narrowEntry = try #require(PiSessionCostCacheIO.loadUnfinishedEntries(
            pricingKey: pricingKey, cacheRoot: env.cacheRoot, calendar: calendar)[canonicalA])
        #expect(narrowEntry.usage.skippedDays.lastBefore != nil)

        // Step 2: Repair B and seed a 365-day complete cache holding both day -90 (10), today (20), and B (5).
        try env.jsonl([Self.entry(env: env, day: today, id: "turn-b", input: 5, output: 0)])
            .write(to: fileB, atomically: true, encoding: .utf8)
        let wideBase = try Self.countedScan(
            provider: .pi, since: offset(-364), until: today, now: today.addingTimeInterval(1), options: options)
        #expect(wideBase.result.isComplete)
        #expect(wideBase.result.report.summary?.totalTokens == 35)
        #expect(!FileManager.default.fileExists(atPath: unfinishedURL.path))

        // Step 3: Re-introduce the narrower 30-day unfinished entry (same metadata, narrower window).
        let diskMatcher: (String, PiSessionFileUsage) -> Bool = { path, entry in
            guard let itemAttrs = try? FileManager.default.attributesOfItem(atPath: path),
                  let device = itemAttrs[.systemNumber] as? NSNumber,
                  let inode = itemAttrs[.systemFileNumber] as? NSNumber,
                  let modDate = itemAttrs[.modificationDate] as? Date,
                  let itemSize = (itemAttrs[.size] as? NSNumber)?.int64Value
            else { return false }
            return entry.fileIdentity == "\(device):\(inode)"
                && entry.mtimeUnixMs == Int64(modDate.timeIntervalSince1970 * 1000)
                && entry.size == itemSize
                && entry.parsedBytes == itemSize
        }
        try PiSessionCostCacheIO.updateUnfinishedFiles(
            newlyParsed: [canonicalA: narrowEntry],
            pricingKey: pricingKey,
            cacheRoot: env.cacheRoot,
            calendar: calendar,
            fileMatchesCurrentDisk: diskMatcher)
        #expect(FileManager.default.fileExists(atPath: unfinishedURL.path))

        // Step 4: Ordinary 365-day refresh must treat them as agreeing (0 reparses) and prune the narrow row.
        let recovered = try Self.countedScan(
            provider: .pi, since: offset(-364), until: today, now: today.addingTimeInterval(2), options: options)
        #expect(recovered.result.isComplete)
        #expect(recovered.result.report.summary?.totalTokens == 35)
        #expect(recovered.parses == 0)
        #expect(!FileManager.default.fileExists(atPath: unfinishedURL.path))
    }
}
