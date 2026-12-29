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
        let fixture = try Fixture(env: env, outsideCount: earlyToken ? 1 : 0)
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

    enum PreviousFork: CaseIterable, Sendable {
        case complete, partial, interruptedRecovery
    }

    @Test(arguments: PreviousFork.allCases)
    func `a replacement session does not wait for the previous fork parent`(previous: PreviousFork) throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fixture = try Fixture(env: env)
        let initial = try fixture.scan(pass: 0, slice: previous == .complete ? 0 : 1024)
        try fixture.appendPadding()
        try fixture.appendParent(input: 110, second: 30)
        let child = fixture.parent.deletingLastPathComponent().appendingPathComponent("child.jsonl")
        var padding = ""
        if previous == .interruptedRecovery {
            var cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
            let anchor = try #require(initial.child.codexTokenIndexAnchor)
            cache.files[child.path]?.codexPendingSourcePricing = [:]
            cache.files[child.path]?.codexPendingSourcePricingAnchor = anchor
            _ = CostUsageStoreAccess.replace(cacheRoot: env.cacheRoot, home: env.codexStoreHome, cache: cache)
            let saved = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
            #expect(saved.files[child.path]?.codexPendingSourcePricing?.isEmpty == true)
            #expect(saved.files[child.path]?.codexPendingSourcePricingAnchor == anchor)
            padding = String(repeating: "x", count: 2048)
        }
        let replacement = try env.jsonl([
            ["type": "session_meta", "timestamp": env.isoString(for: fixture.day), "payload": ["id": "standalone"]],
            Fixture.token(env, day: fixture.day, input: 390, second: 41),
            ["type": "padding", "text": padding],
        ])
        try Data(replacement.utf8).write(to: child, options: .atomic)
        try FileManager.default.setAttributes(
            [.modificationDate: fixture.day.addingTimeInterval(50)], ofItemAtPath: child.path)
        let first = try fixture.scan(pass: 1, slice: 1024)
        #expect(first.pending)
        #expect(first.child.sessionId == "standalone")
        #expect(first.child.forkedFromId == nil)
        if previous == .interruptedRecovery { #expect(first.child.codexScanComplete == false) }
        #expect(first.child.codexPendingSourcePricing == nil)
        #expect(first.child.codexPendingSourcePricingAnchor == nil)
        let row = try #require(first.child.codexRequests?.requiredRows.first)
        #expect(row.unpricedTokens == nil)
        #expect(row.pricingMode == "standard")
        #expect(first.report.summary?.totalTokens == 490)
        let final = try fixture.scan(pass: 2, slice: 0)
        #expect(final.report.summary?.totalTokens == 500)
        #expect(!final.pending)
    }

    enum OwnerChange: CaseIterable, Sendable {
        case deleted, deletedDuringLookback, compressedDuringLookback, compressedWithTail
        case deletedWhenCopyStarts, deletedWhenCopyFinishes
        case replacedFirst, replacedLast, replacedDuringLookback

        var compressesCopy: Bool {
            self == .compressedDuringLookback || self == .compressedWithTail
        }

        var queuesCopy: Bool {
            self == .deletedDuringLookback || self.compressesCopy
        }
    }

    @Test(arguments: OwnerChange.allCases)
    func `a fork copy with a filtered prefix can replace a missing or reassigned owner`(change: OwnerChange) throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fixture = try Fixture(env: env, readArchives: change.compressesCopy)
        let folder = fixture.parent.deletingLastPathComponent()
        let child = folder.appendingPathComponent("child.jsonl")
        let copy = folder.appendingPathComponent(change.queuesCopy ? "rollout-copy.jsonl" : "copy.jsonl")
        let slice = try fixture.seedFilteredCopy(of: child, to: copy, change: change)
        try fixture.changeOwner(change, child: child, copy: copy, slice: slice)
        try fixture.checkRecoveredCopy(copy, slice: slice, change: change)
    }

    @Test
    func `a longer fork copy crosses duplicate requests and padding before its unique tail`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fixture = try Fixture(env: env)
        _ = try fixture.scan(pass: 0, slice: 0)
        let folder = fixture.parent.deletingLastPathComponent()
        let child = folder.appendingPathComponent("child.jsonl")
        let copy = folder.appendingPathComponent("copy.jsonl")
        let suffix = try env.jsonl([
            ["type": "padding", "text": String(repeating: "x", count: 3100)],
            Fixture.token(env, day: fixture.day, input: 270, second: 41),
        ])
        try (Data(contentsOf: child) + Data(suffix.utf8)).write(to: copy)
        try FileManager.default.setAttributes(
            [.modificationDate: fixture.day.addingTimeInterval(-10)], ofItemAtPath: copy.path)
        var offset: Int64 = 0
        for pass in 1...16 {
            let result = try fixture.scan(pass: pass, slice: 1024)
            let cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
            let checkpoint = try #require(cache.files[copy.path])
            let indexed = try #require(checkpoint.parsedBytes)
            #expect(indexed > offset)
            #expect(checkpoint.codexTokenIndexAnchor?.indexedBytes == indexed)
            offset = indexed
            #expect((result.report.summary?.totalTokens ?? 0) <= 270)
            if !result.pending {
                #expect(indexed == checkpoint.size)
                #expect(result.report.summary?.totalTokens == 270)
                break
            }
        }
        #expect(offset == CostUsageScanner.codexFileMetadata(fileURL: copy).size)
        #expect(try fixture.scan(pass: 17, slice: 0).report.summary?.totalTokens == 270)
    }

    @Test
    func `both representations of a finished filtered fork lose their empty checkpoint`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fixture = try Fixture(env: env)
        var child = try fixture.scan(pass: 0, slice: 0).child
        child.days = [:]
        child.codexRequests = nil
        #expect(CostUsageScanner.isCompletedRowlessForkCopy(child))
        child.codexRequests = .loaded([])
        #expect(CostUsageScanner.isCompletedRowlessForkCopy(child))
        child.codexScanComplete = false
        #expect(!CostUsageScanner.canRetireCodexCopy(child))
        #expect(!CostUsageScanner.isCompletedRowlessForkCopy(child))
        child.codexScanComplete = true
        child.parsedBytes = child.size - 1
        #expect(!CostUsageScanner.canRetireCodexCopy(child))
        #expect(!CostUsageScanner.isCompletedRowlessForkCopy(child))
        child.parsedBytes = child.size
        #expect(CostUsageScanner.canRetireCodexCopy(child))
        child.codexArchived = true
        #expect(!CostUsageScanner.isCompletedRowlessForkCopy(child))
        child.codexArchived = false
        child.codexNextUsageRowIndex = 0
        #expect(!CostUsageScanner.isCompletedRowlessForkCopy(child))
    }

    @Test
    func `copies containing only out of window requests retain the fork checkpoint`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fixture = try Fixture(env: env, outsideCount: 16)
        let folder = fixture.parent.deletingLastPathComponent()
        let child = folder.appendingPathComponent("child.jsonl")
        try FileManager.default.copyItem(at: child, to: folder.appendingPathComponent("copy.jsonl"))
        let result = try fixture.scan(pass: 0, slice: 0)
        #expect(result.child.codexScanComplete == true)
        #expect(result.child.days.isEmpty)
        #expect(result.child.codexTokenIndexAnchor?.indexedBytes == result.child.size)
        #expect(result.report.summary?.totalTokens == 100)
    }

    @Test(arguments: [true, false], [true, false])
    func `a compressed fork keeps its indexed requests after a longer plain copy disappears`(
        touchOwner: Bool, compressBoth: Bool) throws
    {
        // Compression can happen between restoring the cache and reconciling the copies.
        var moment = 0
        while true {
            let env = try CostUsageTestEnvironment()
            defer { env.cleanup() }
            let fixture = try Fixture(env: env)
            let folder = fixture.parent.deletingLastPathComponent()
            let plain = folder.appendingPathComponent("rollout-child.jsonl")
            try FileManager.default.moveItem(at: folder.appendingPathComponent("child.jsonl"), to: plain)
            let first = try fixture.scan(pass: 0, slice: 0)
            #expect(first.report.summary?.totalTokens == 260)
            let copy = folder.appendingPathComponent("rollout-copy.jsonl")
            var longer = try Data(contentsOf: plain)
            try longer.append(Data(env.jsonl([["type": "padding", "text": String(repeating: "x", count: 2048)]]).utf8))
            try longer.write(to: copy)
            if touchOwner {
                try FileManager.default.setAttributes(
                    [.modificationDate: fixture.day.addingTimeInterval(2)], ofItemAtPath: plain.path)
            }
            try FileManager.default.setAttributes(
                [.modificationDate: fixture.day.addingTimeInterval(60)], ofItemAtPath: copy.path)
            var checks = 0
            let next = try fixture.scan(pass: 1, slice: 0) {
                defer { checks += 1 }
                guard checks == moment else { return }
                for path in compressBoth ? [plain, copy] : [plain] {
                    try Data("archive is never read".utf8).write(to: path.appendingPathExtension("zst"))
                    try FileManager.default.removeItem(at: path)
                }
            }
            if checks <= moment { break }
            #expect(next.report.summary?.totalTokens == 260)
            let indexed = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
            #expect(indexed.files[plain.path]?.codexRows?.count == 16, "check \(moment)")
            try FileManager.default.removeItem(at: compressBoth ? copy.appendingPathExtension("zst") : copy)
            let remaining = try fixture.scan(pass: 2, slice: 0)
            #expect(remaining.report.summary?.totalTokens == 260)
            #expect(remaining.report.summary?.totalCostUSD == first.report.summary?.totalCostUSD)
            #expect(remaining.child.codexRows?.count == 16, "check \(moment)")
            moment += 1
        }
        #expect(moment > 3)
    }

    @Test(arguments: [false, true])
    func `a listed fork moving to the archive directory keeps its separate requests`(timed: Bool) throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fixture = try Fixture(env: env)
        let folder = fixture.parent.deletingLastPathComponent()
        let child = folder.appendingPathComponent("rollout-child.jsonl")
        try FileManager.default.moveItem(at: folder.appendingPathComponent("child.jsonl"), to: child)
        let copy = folder.appendingPathComponent("copy.jsonl")
        try fixture.writeDistinctCopy(of: child, to: copy)
        let initial = try fixture.scan(pass: 0, slice: 0)
        #expect(initial.report.summary?.totalTokens == 270)
        if timed {
            var cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
            cache.codexScanCatchUpPending = true
            cache.codexActiveLookbackState = try .init(
                scanSinceKey: #require(cache.scanSinceKey),
                rootPaths: #require(cache.roots).keys.sorted(),
                pendingFilePaths: [copy.path, child.path])
            #expect(!CostUsageStoreAccess.replace(
                cacheRoot: env.cacheRoot, home: env.codexStoreHome, cache: cache).catchUpRequired)
        }
        let recorder = CostUsageScanner.CodexScanWorkRecorder()
        var moved = false
        let during = try fixture.scan(pass: 1, slice: 0, timed: timed, recorder: recorder) {
            guard !moved, recorder.attemptedCodexFilePaths().contains(copy.path) else { return }
            try FileManager.default.moveItem(
                at: child, to: env.codexArchivedSessionsRoot.appendingPathComponent(child.lastPathComponent))
            moved = true
        }
        #expect(moved)
        #expect(during.report.summary?.totalTokens == 270)
        let saved = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(saved.files[child.path]?.codexScanFileId == "zstd:missing")
        #expect(try fixture.scan(pass: 2, slice: 0).report.summary?.totalTokens == 270)
    }

    @Test(arguments: [false, true])
    func `a narrow scan keeps a missing fork copy that billed only earlier days`(newCopy: Bool) throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fixture = try Fixture(env: env, outsideCount: 16)
        let earlier = fixture.day.addingTimeInterval(-2 * 86400)
        let key = CostUsageScanner.CostUsageDayRange.dayKey(from: earlier)
        let folder = fixture.parent.deletingLastPathComponent()
        let child = folder.appendingPathComponent("child.jsonl")
        let copy = folder.appendingPathComponent("copy.jsonl")
        if !newCopy { try fixture.writeDistinctCopy(of: child, to: copy) }
        let first = try fixture.scan(pass: 0, slice: 0, since: earlier)
        #expect(first.report.summary?.totalTokens == (newCopy ? 260 : 270))
        let before = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let old = try #require(before.files[child.path])
        #expect(old.codexRows?.count == 16)
        if newCopy { try fixture.writeDistinctCopy(of: child, to: copy) }
        try FileManager.default.removeItem(at: child)
        let narrow = try fixture.scan(pass: 1, slice: 0)
        #expect(narrow.report.summary?.totalTokens == 110)
        let after = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(after.files[child.path]?.codexRows?.count == 16)
        #expect(after.files[child.path]?.days[key] == old.days[key])
        #expect(after.days[key] == before.days[key])
    }

    @Test(arguments: [false, true])
    func `replacing a missing fork in a narrow scan recovers its earlier prefix`(compressed: Bool) throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fixture = try Fixture(env: env, outsideCount: 1, readArchives: compressed)
        let earlier = fixture.day.addingTimeInterval(-2 * 86400)
        let key = CostUsageScanner.CostUsageDayRange.dayKey(from: earlier)
        let folder = fixture.parent.deletingLastPathComponent()
        let child = folder.appendingPathComponent("child.jsonl")
        let copy = folder.appendingPathComponent("rollout-copy.jsonl")
        let first = try fixture.scan(pass: 0, slice: 0, since: earlier)
        #expect(first.report.summary?.totalTokens == 260)
        var contents = try Data(contentsOf: child)
        let tail = Fixture.token(env, day: fixture.day, input: 270, second: 41)
        try contents.append(Data(env.jsonl([tail]).utf8))
        try contents.write(to: copy)
        try FileManager.default.setAttributes(
            [.modificationDate: fixture.day.addingTimeInterval(-1)], ofItemAtPath: copy.path)
        let before = try fixture.scan(pass: 1, slice: 0, since: earlier)
        #expect(before.report.summary?.totalTokens == 270)
        let stored = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(stored.files[copy.path]?.codexRows?.count == 1)
        if compressed {
            let text = try String(contentsOf: copy, encoding: .utf8)
            try CostUsageArchivedRolloutTests.frame(text).write(to: copy.appendingPathExtension("zst"))
            try FileManager.default.removeItem(at: copy)
        }
        try FileManager.default.removeItem(at: child)

        var narrow = try fixture.scan(pass: 2, slice: 0)
        if compressed {
            #expect(narrow.pending)
            narrow = try fixture.scan(pass: 3, slice: 0)
        }
        #expect(!narrow.pending)
        #expect(narrow.report.summary?.totalTokens == 260)
        #expect(narrow.child.days[key] == first.child.days[key])
        let wide = try fixture.scan(pass: 4, slice: 0, since: earlier)
        #expect(wide.report.summary?.totalTokens == 270)
        // Regrouping the same requests from two files into one can move the final bit.
        let oldCost = try #require(before.report.summary?.totalCostUSD)
        let recoveredCost = try #require(wide.report.summary?.totalCostUSD)
        #expect(abs(recoveredCost - oldCost) <= oldCost.ulp)
        #expect(wide.child.codexRows?.count == 17)
    }

    @Test
    func `archived copies recover one shared prefix and both independent tails`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fixture = try Fixture(env: env, readArchives: true)
        let folder = fixture.parent.deletingLastPathComponent()
        let child = folder.appendingPathComponent("child.jsonl")
        let prefix = try Data(contentsOf: child)
        let initial = try fixture.scan(pass: 0, slice: 0)
        #expect(initial.report.summary?.totalTokens == 260)
        let copies = ["rollout-b.jsonl", "rollout-c.jsonl"].map { folder.appendingPathComponent($0) }
        for (index, copy) in copies.enumerated() {
            let token = Fixture.token(env, day: fixture.day, input: 270 + index * 10, second: 41 + index)
            let contents = try prefix + Data(env.jsonl([token]).utf8)
            try contents.write(to: copy)
            try FileManager.default.setAttributes(
                [.modificationDate: fixture.day.addingTimeInterval(-1)], ofItemAtPath: copy.path)
        }
        #expect(try fixture.scan(pass: 1, slice: 0).report.summary?.totalTokens == 290)
        var pricedCache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        var pricedCopy = try #require(pricedCache.files[copies[0].path])
        var knownRows = try #require(pricedCopy.codexRows)
        #expect(knownRows.count == 1)
        knownRows[0].pricingModel = "gpt-5.4"
        knownRows[0].pricingMode = "priority"
        pricedCopy.codexRows = knownRows
        pricedCache.files[copies[0].path] = pricedCopy
        #expect(!CostUsageStoreAccess.replace(
            cacheRoot: env.cacheRoot, home: env.codexStoreHome, cache: pricedCache).catchUpRequired)
        let persisted = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(persisted.files[copies[0].path]?.codexRows?.first?.pricingMode == "priority")
        for copy in copies {
            let text = try String(contentsOf: copy, encoding: .utf8)
            try CostUsageArchivedRolloutTests.frame(text).write(to: copy.appendingPathExtension("zst"))
            try FileManager.default.removeItem(at: copy)
        }
        let replacement = try env.jsonl([
            ["type": "session_meta", "timestamp": env.isoString(for: fixture.day), "payload": ["id": "standalone"]],
            Fixture.token(env, day: fixture.day, input: 390, second: 1),
        ])
        try Data(replacement.utf8).write(to: child, options: .atomic)
        #expect(try fixture.scan(pass: 2, slice: 0).pending)
        let restored = try fixture.scan(pass: 3, slice: 0)
        #expect(!restored.pending)
        #expect(restored.report.summary?.totalTokens == 680)
        let saved = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(copies.compactMap { saved.files[$0.path]?.codexRows?.count }.sorted() == [1, 17])
        let recovered = try #require(saved.files[copies[0].path]?.codexRows?.first {
            $0.eventIndex == knownRows[0].eventIndex
        })
        #expect(recovered.pricingMode == "priority")
        #expect(recovered.pricingModel == "gpt-5.4")
        #expect(try fixture.scan(pass: 4, slice: 0).report.summary?.totalTokens == 680)
    }

    @Test
    func `a narrow scan keeps earlier fork requests with their retained totals`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fixture = try Fixture(env: env, outsideCount: 1)
        let earlier = fixture.day.addingTimeInterval(-2 * 86400)
        let key = CostUsageScanner.CostUsageDayRange.dayKey(from: earlier)
        let first = try fixture.scan(pass: 0, slice: 0, since: earlier)
        let child = fixture.parent.deletingLastPathComponent().appendingPathComponent("child.jsonl")
        let copy = child.deletingLastPathComponent().appendingPathComponent("copy.jsonl")
        try FileManager.default.copyItem(at: child, to: copy)
        // An older cache can already contain the same request under both paths.
        var cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        var duplicate = first.child
        duplicate.codexScanFileId = nil
        cache.files[copy.path] = duplicate
        CostUsageScanner.applyFileDays(cache: &cache, fileDays: duplicate.days, sign: 1)
        #expect(!CostUsageStoreAccess.replace(cacheRoot: env.cacheRoot, home: env.codexStoreHome, cache: cache)
            .catchUpRequired)

        let narrow = try fixture.scan(pass: 1, slice: 0)
        #expect(narrow.report.summary?.totalTokens == 250)
        let stored = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(stored.days[key] == cache.days[key])
        let siblings = stored.files.values.filter { $0.sessionId == "child" }
        #expect(siblings.count == 2)
        for file in siblings {
            let older = try #require(file.codexRows?.filter { $0.day == key })
            #expect(older.count == 1)
            #expect(CostUsageScanner.codexFileDays(rows: older)[key] == file.days[key])
        }
        let wide = try fixture.scan(pass: 2, slice: 0, since: earlier)
        #expect(wide.report.summary?.totalTokens == first.report.summary?.totalTokens)
        #expect(wide.report.summary?.totalCostUSD == first.report.summary?.totalCostUSD)
    }
}

extension CostUsageForkBaselineReuseTests {
    @Test(arguments: [false, true])
    func `a growing fork rechecks edits before the tail anchor and resumes its bounded scan`(
        appendDuringScan: Bool) throws
    {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fixture = try Fixture(env: env)
        let child = fixture.parent.deletingLastPathComponent().appendingPathComponent("child.jsonl")
        let original = try String(contentsOf: child, encoding: .utf8)
        let header = try #require(original.split(separator: "\n").first)
        let first = try env.jsonl([Fixture.token(env, day: fixture.day, input: 130, second: 4)])
        let padding = try env.jsonl([["type": "padding", "text": String(repeating: "x", count: 72 * 1024)]])
        try Data((String(header) + "\n" + first + padding).utf8).write(to: child)
        try FileManager.default.setAttributes([.modificationDate: fixture.day], ofItemAtPath: child.path)
        let seed = try fixture.scan(pass: 0, slice: 0).child
        let anchor = try #require(seed.codexTokenIndexAnchor)
        #expect(anchor.windowStart > 0)
        #expect(seed.parsedBytes == seed.size)
        #expect(seed.codexRows?.map(\.input) == [30])

        // Correct 30 owned tokens to 20 without changing the inode, lineage or indexed tail.
        let corrected = try env.jsonl([Fixture.token(env, day: fixture.day, input: 120, second: 4)])
        #expect(corrected.utf8.count == first.utf8.count)
        let handle = try FileHandle(forWritingTo: child)
        try handle.seek(toOffset: UInt64(header.utf8.count + 1))
        try handle.write(contentsOf: Data(corrected.utf8))
        try handle.close()

        func append(_ input: Int, second: Int) throws {
            try fixture.append([
                "type": "event_msg", "timestamp": env.isoString(for: fixture.day.addingTimeInterval(Double(second))),
                "payload": ["type": "token_count", "info": [
                    "model": "gpt-5.4",
                    "last_token_usage": ["input_tokens": input, "cached_input_tokens": 0, "output_tokens": 0],
                ]],
            ], to: child)
        }
        try append(30, second: 5)
        let metadata = CostUsageScanner.codexFileMetadata(fileURL: child)
        #expect(metadata.fileId == seed.codexScanFileId)
        #expect(CostUsageScanner.codexTokenIndexAnchorMatches(anchor, fileURL: child, metadata: metadata))
        #expect(CostUsageScanner.pendingCodexScanWorkBytes(metadata: metadata, cached: seed) == metadata.size)

        let slice: Int64 = 16 * 1024
        var result = try fixture.scan(pass: 1, slice: slice)
        #expect(result.pending)
        #expect(result.child.parsedBytes == slice)
        if appendDuringScan { try append(1, second: 6) }
        for pass in 2...5 {
            result = try fixture.scan(pass: pass, slice: slice)
            #expect(result.child.parsedBytes == min(Int64(pass) * slice, metadata.size))
        }
        #expect(result.child.codexRows?.map(\.input) == [20, 30])
        if appendDuringScan {
            #expect(result.child.size > metadata.size)
            #expect(result.child.codexScanTargetSize == metadata.size)
            result = try fixture.scan(pass: 6, slice: slice)
            #expect(result.child.codexRows?.map(\.input) == [20, 30, 1])
        }
        #expect(result.child.parsedBytes == result.child.size)
        #expect(!result.pending)
        #expect(result.report.summary?.totalTokens == (appendDuringScan ? 151 : 150))
        #expect(try fixture.scan(pass: 7, slice: 0).report.summary?.totalTokens == result.report.summary?.totalTokens)
    }

    private struct Fixture {
        let env: CostUsageTestEnvironment
        let day: Date
        let dayKey: String
        let parent: URL
        let archives: CostUsageScanner.CodexArchives.Pause?

        init(env: CostUsageTestEnvironment, cutoff: Int = 1, outsideCount: Int = 0, readArchives: Bool = false) throws {
            self.archives = readArchives ? CostUsageScanner.CodexArchives.Pause() : nil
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
                let date = index <= outsideCount ? day.addingTimeInterval(-2 * 86400) : day
                return Self.token(env, day: date, input: 100 + index * 10, second: 3 + index)
            }
            let child = try env.writeCodexSessionFile(
                day: day, filename: "child.jsonl", contents: env.jsonl([metadata] + rows))
            // Scan the parent first so the initial child prefix already has a resolved baseline.
            try FileManager.default.setAttributes([.modificationDate: day], ofItemAtPath: child.path)
            try FileManager.default.setAttributes(
                [.modificationDate: day.addingTimeInterval(1)], ofItemAtPath: self.parent.path)
        }

        func seedFilteredCopy(of child: URL, to copy: URL, change: OwnerChange) throws -> Int64 {
            let payload = try Data(contentsOf: child)
            let slice = Int64(payload.count)
            let tail: [String: Any] = change == .compressedWithTail
                ? Self.token(self.env, day: self.day, input: 270, second: 41)
                : ["type": "padding", "text": "tail"]
            let full = try payload + Data(self.env.jsonl([tail]).utf8)
            try full.write(to: child)
            try FileManager.default.setAttributes([.modificationDate: self.day], ofItemAtPath: child.path)
            // Persist the actual prefix checkpoint with all its requests assigned to
            // the complete owner. Only the copy has the optional final request.
            var prefix = try self.scan(pass: 0, slice: slice).child
            #expect(prefix.parsedBytes == slice)
            #expect(prefix.codexScanComplete == false)
            if change == .compressedWithTail { try payload.write(to: child) }
            _ = try self.scan(pass: 1, slice: 0)
            try full.write(to: copy)
            try FileManager.default.setAttributes(
                [.modificationDate: self.day.addingTimeInterval(60)], ofItemAtPath: copy.path)
            let metadata = CostUsageScanner.codexFileMetadata(fileURL: copy)
            prefix.codexScanFileId = metadata.fileId
            prefix.mtimeUnixMs = metadata.mtimeUnixMs
            prefix.days = [:]
            prefix.codexStandardTokens = nil
            prefix.codexRequests = .loaded([])
            var cache = CostUsageStoreAccess.read(cacheRoot: self.env.cacheRoot, home: self.env.codexStoreHome)
            cache.files[copy.path] = prefix
            if change.queuesCopy {
                // Only the copy and parent are queued. The original disappears after
                // the copy finishes its last slice, but before batch reconciliation.
                let roots = try #require(cache.roots).keys.sorted()
                cache.codexActiveLookbackState = try .init(
                    scanSinceKey: #require(cache.scanSinceKey),
                    rootPaths: roots,
                    completedRootPaths: roots,
                    pendingFilePaths: [copy.path, self.parent.path])
            }
            _ = CostUsageStoreAccess.replace(cacheRoot: self.env.cacheRoot, home: self.env.codexStoreHome, cache: cache)
            return slice
        }

        func changeOwner(_ change: OwnerChange, child: URL, copy: URL, slice: Int64) throws {
            func copyUsage() -> CostUsageFileUsage? {
                CostUsageStoreAccess.read(cacheRoot: self.env.cacheRoot, home: self.env.codexStoreHome).files[copy.path]
            }
            #expect(copyUsage()?.codexScanComplete == false)
            #expect(copyUsage()?.days.isEmpty == true)
            if change.queuesCopy {
                let recorder = CostUsageScanner.CodexScanWorkRecorder()
                var removed = false
                let tail = try self.scan(pass: 3, slice: slice, recorder: recorder) {
                    guard !removed, recorder.attemptedCodexFilePaths().contains(self.parent.path) else { return }
                    #expect(recorder.attemptedCodexFilePaths().contains(copy.path))
                    if change.compressesCopy {
                        let text = try String(contentsOf: copy, encoding: .utf8)
                        try CostUsageArchivedRolloutTests.frame(text).write(to: copy.appendingPathExtension("zst"))
                        try FileManager.default.removeItem(at: copy)
                    }
                    try FileManager.default.removeItem(at: child)
                    removed = true
                }
                #expect(removed)
                #expect(!recorder.attemptedCodexFilePaths().contains(child.path))
                #expect(tail.pending)
                let saved = CostUsageStoreAccess.read(cacheRoot: self.env.cacheRoot, home: self.env.codexStoreHome)
                #expect(saved.files[child.path] == nil)
                #expect(saved.files[copy.path]?.codexScanComplete == false)
                if change.compressesCopy {
                    #expect(saved.files[copy.path]?.codexArchived == true)
                    #expect(saved.codexActiveLookbackState?.pendingFilePaths.contains(copy.path) != true)
                    if change == .compressedWithTail {
                        #expect(saved.files[copy.path]?.codexRows?.count == 1)
                        #expect(saved.files[copy.path]?.days[self.dayKey]?["gpt-5.4"] == [10, 0, 0])
                    }
                } else {
                    #expect(saved.files[copy.path]?.forkBaselineDependencyKey == nil)
                    #expect(saved.codexActiveLookbackState?.pendingFilePaths.contains(copy.path) == true)
                }
            } else if change == .deleted {
                let extra = String(repeating: "x", count: Int(slice * 3))
                _ = try self.env.writeCodexSessionFile(
                    day: self.day,
                    filename: "work.jsonl",
                    contents: self.env.jsonl([
                        ["type": "session_meta", "payload": ["id": "work"]],
                        ["type": "padding", "text": extra],
                    ]))
                let tail = try self.scan(pass: 3, slice: slice)
                #expect(tail.pending)
                #expect(tail.report.summary?.totalTokens == 260)
                #expect(copyUsage() == nil)
                try FileManager.default.removeItem(at: child)
            } else if change == .deletedWhenCopyStarts || change == .deletedWhenCopyFinishes {
                try FileManager.default.setAttributes(
                    [.modificationDate: self.day.addingTimeInterval(80)], ofItemAtPath: child.path)
                let recorder = CostUsageScanner.CodexScanWorkRecorder()
                let trigger = change == .deletedWhenCopyStarts ? copy : self.parent
                var removed = false
                let batch = try self.scan(pass: 3, slice: 0, recorder: recorder) {
                    let attempted = recorder.attemptedCodexFilePaths()
                    guard !removed, attempted.contains(trigger.path) else { return }
                    #expect(attempted.contains(child.path))
                    #expect(attempted.contains(copy.path))
                    try FileManager.default.removeItem(at: child)
                    removed = true
                }
                #expect(removed)
                #expect(batch.pending || batch.report.summary?.totalTokens == 260)
                #expect(copyUsage() != nil)
            } else {
                let standalone = try self.env.jsonl([
                    [
                        "type": "session_meta",
                        "timestamp": self.env.isoString(for: self.day),
                        "payload": ["id": "standalone"],
                    ],
                    Fixture.token(self.env, day: self.day, input: 390, second: 41),
                ])
                try Data(standalone.utf8).write(to: child, options: .atomic)
                try FileManager.default.setAttributes(
                    [.modificationDate: self.day.addingTimeInterval(change == .replacedFirst ? 80 : 40)],
                    ofItemAtPath: child.path)
            }
        }

        func checkRecoveredCopy(_ copy: URL, slice: Int64, change: OwnerChange) throws {
            func copyUsage() -> CostUsageFileUsage? {
                CostUsageStoreAccess.read(cacheRoot: self.env.cacheRoot, home: self.env.codexStoreHome).files[copy.path]
            }
            let expected = switch change {
            case .replacedFirst, .replacedLast, .replacedDuringLookback: 650
            case .compressedWithTail: 270
            default: 260
            }
            let timed = change == .replacedDuringLookback
            var remaining = try self.scan(pass: 4, slice: slice, timed: timed)
            for pass in 5...15 where remaining.pending {
                #expect((remaining.report.summary?.totalTokens ?? 0) <= expected)
                remaining = try self.scan(pass: pass, slice: slice, timed: timed)
            }
            #expect(!remaining.pending)
            #expect(remaining.report.summary?.totalTokens == expected)
            let requests = change == .compressedWithTail ? 17 : 16
            #expect(copyUsage()?.days[self.dayKey]?["gpt-5.4"] == [requests * 10, 0, 0])
            if change.compressesCopy {
                #expect(copyUsage()?.codexScanFileId == "zstd:complete")
                #expect(copyUsage()?.codexRows?.count == requests)
            }
            #expect(try self.scan(pass: 16, slice: 0).report.summary?.totalTokens == expected)
        }

        func writeDistinctCopy(of child: URL, to copy: URL) throws {
            let original = try String(contentsOf: child, encoding: .utf8)
            let metadata = try #require(original.split(separator: "\n").first)
            let today = try self.env.jsonl([Self.token(self.env, day: self.day, input: 110, second: 60)])
            try Data((String(metadata) + "\n" + today).utf8).write(to: copy)
            try FileManager.default.setAttributes(
                [.modificationDate: self.day.addingTimeInterval(60)], ofItemAtPath: copy.path)
        }

        func writeGrandchild(cutoff: Int) throws -> URL {
            let fork = self.env.isoString(for: self.day.addingTimeInterval(Double(cutoff)))
            let metadata: [String: Any] = [
                "type": "session_meta", "timestamp": fork,
                "payload": ["id": "grandchild", "forked_from_id": "child", "timestamp": fork],
            ]
            let leaf = try self.env.writeCodexSessionFile(
                day: self.day,
                filename: "grandchild.jsonl",
                contents: self.env.jsonl([
                    metadata,
                    Self.token(self.env, day: self.day, input: 280, second: 21),
                    ["type": "padding", "text": String(repeating: "x", count: 3550)],
                    Self.token(self.env, day: self.day, input: 300, second: 22),
                ]))
            try FileManager.default.setAttributes(
                [.modificationDate: self.day.addingTimeInterval(-2)], ofItemAtPath: leaf.path)
            return leaf
        }

        func readGrandchild(_ leaf: URL) throws -> CostUsageFileUsage {
            let cache = CostUsageStoreAccess.read(cacheRoot: self.env.cacheRoot, home: self.env.codexStoreHome)
            return try #require(cache.files[leaf.path])
        }

        func append(_ row: [String: Any], to file: URL) throws {
            let writer = try FileHandle(forWritingTo: file)
            defer { try? writer.close() }
            try writer.seekToEnd()
            try writer.write(contentsOf: Data(self.env.jsonl([row]).utf8))
        }

        func appendPadding() throws {
            try self.append(["type": "padding", "text": String(repeating: "x", count: 3550)], to: self.parent)
        }

        func appendParent(input: Int, second: Int) throws {
            try self.append(Self.token(self.env, day: self.day, input: input, second: second), to: self.parent)
            try FileManager.default.setAttributes(
                [.modificationDate: self.day.addingTimeInterval(Double(second))], ofItemAtPath: self.parent.path)
        }

        func scan(
            pass: Int,
            slice: Int64,
            timed: Bool = false,
            since: Date? = nil,
            forceRescan: Bool = false,
            recorder: CostUsageScanner.CodexScanWorkRecorder? = nil,
            check: CostUsageScanner.CancellationCheck? = nil) throws
            -> (child: CostUsageFileUsage, pending: Bool, report: CostUsageDailyReport)
        {
            var options = CostUsageScanner.Options(
                codexSessionsRoot: self.env.codexSessionsRoot,
                cacheRoot: self.env.cacheRoot,
                codexTraceDatabaseURL: self.env.root.appendingPathComponent("missing.sqlite"),
                maxCodexSessionFileBytes: slice,
                maxCodexScanBytesPerRefresh: 0)
            options.refreshMinIntervalSeconds = 0
            options.forceRescan = forceRescan
            if let archives {
                options.readCodexArchives = true
                options.codexArchivePause = archives
            }
            options.codexScanWorkRecorderForTesting = recorder
            if timed { options.maxCodexScanDurationPerRefresh = 1 }
            let report = try CostUsageScanner.loadDailyReportCancellable(
                provider: .codex,
                since: since ?? self.day,
                until: self.day,
                now: self.day.addingTimeInterval(Double(60 + pass)),
                options: options,
                checkCancellation: check)
            let cache = CostUsageStoreAccess.read(cacheRoot: self.env.cacheRoot, home: self.env.codexStoreHome)
            let child = try #require(cache.files.values
                .first { $0.sessionId == "child" || $0.sessionId == "standalone" })
            return try (child, #require(cache.codexScanCatchUpPending as Bool?), report)
        }

        static func token(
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

extension CostUsageForkBaselineReuseTests {
    @Test(arguments: [true, false])
    func `a deferred archive mirror keeps the intervening bare request across slices`(earlyMirror: Bool) throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fixture = try Fixture(env: env, readArchives: true)
        _ = try fixture.scan(pass: 0, slice: 0)
        try fixture.append(["type": "padding", "text": String(repeating: "x", count: 1400)], to: fixture.parent)
        try fixture.appendParent(input: 120, second: 30)
        let cutoff = env.isoString(for: fixture.day.addingTimeInterval(1))
        let time = env.isoString(for: fixture.day.addingTimeInterval(10))
        let count = [30, 0, 0, 0]
        let total = [130, 0, 0, 0]
        let mirror = CostUsageCodexRequestLedgerTests.record(
            id: "typed", owner: "sibling", timestamp: time, usage: count, total: total)
        var records: [[String: Any]] = [
            ["type": "session_meta", "timestamp": cutoff, "payload": [
                "id": "sibling", "forked_from_id": "parent", "timestamp": cutoff,
            ]],
            CostUsageCodexRequestLedgerTests.legacy(timestamp: time, usage: count, total: total),
        ]
        if earlyMirror { records.append(mirror) }
        records.append(["timestamp": time, "model": "gpt-5.4", "usage": ["prompt_tokens": 7, "completion_tokens": 0]])
        records.append(["type": "padding", "text": String(repeating: "x", count: 1800)])
        if !earlyMirror { records.append(mirror) }
        let folder = fixture.parent.deletingLastPathComponent()
        let file = folder.appendingPathComponent("rollout-ledger.jsonl")
        let frame = try CostUsageArchivedRolloutTests.frame(env.jsonl(records))
        try frame.write(to: file.appendingPathExtension("zst"))
        for pass in 1...5 {
            _ = try fixture.scan(pass: pass, slice: 1024)
        }
        let cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let rows = try #require(cache.files[file.path]?.codexRows)
        #expect(rows.map(\.input) == (earlyMirror ? [30, 7] : [7, 30]))
        #expect(rows.compactMap(\.eventIndex) == [1, 2])
        try frame.write(to: folder.appendingPathComponent("rollout-repeat.jsonl.zst"))
        #expect(try fixture.scan(pass: 6, slice: 0).report.summary?.totalTokens == 317)
    }

    @Test(arguments: [false, true], [false, true])
    func `live siblings use a covered cutoff and archived forks replay the indexed frame`(
        archiveCopy: Bool, archiveSibling: Bool) throws
    {
        for late in [false, true] {
            try Self.checkIndependentFork(archiveCopy: archiveCopy, archiveSibling: archiveSibling, late: late)
        }
    }

    private static func checkIndependentFork(archiveCopy: Bool, archiveSibling: Bool, late: Bool) throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fixture = try Fixture(env: env, readArchives: archiveCopy || archiveSibling)
        #expect(try fixture.scan(pass: 0, slice: 0).report.summary?.totalTokens == 260)
        try fixture.appendPadding()
        try fixture.appendParent(input: 120, second: late ? 1 : 30)

        // Live files run before archives, exercising both orders against the same parent index.
        let folder = fixture.parent.deletingLastPathComponent()
        func write(_ name: String, contents: String, archived: Bool) throws -> URL {
            let file = folder.appendingPathComponent("rollout-\(name).jsonl")
            if archived {
                try CostUsageArchivedRolloutTests.frame(contents).write(to: file.appendingPathExtension("zst"))
            } else {
                try Data(contents.utf8).write(to: file)
                try FileManager.default.setAttributes([.modificationDate: fixture.day], ofItemAtPath: file.path)
            }
            return file
        }
        let original = try String(contentsOf: folder.appendingPathComponent("child.jsonl"), encoding: .utf8)
        let prefix = original.split(separator: "\n").prefix(2).joined(separator: "\n") + "\n"
        let copy = try write("copy", contents: prefix, archived: archiveCopy)
        let fork = env.isoString(for: fixture.day.addingTimeInterval(1))
        let subagent = archiveSibling && archiveCopy && !late
        var metadata: [String: Any] = ["id": "sibling", "forked_from_id": "parent", "timestamp": fork]
        if subagent { metadata["source"] = ["subagent": ["thread_spawn": ["parent_thread_id": "parent"]]] }
        var siblingRecords = try env.jsonl([["type": "session_meta", "timestamp": fork, "payload": metadata]])
        if subagent {
            siblingRecords += try env.jsonl([[
                "type": "session_meta", "timestamp": fork, "payload": ["id": "parent", "timestamp": fork],
            ]])
        }
        siblingRecords += try env.jsonl([Fixture.token(env, day: fixture.day, input: 130, second: 21)])
        let split = archiveSibling && !archiveCopy && late
        let bare = archiveSibling && archiveCopy ? 7 : 0
        if bare > 0 {
            siblingRecords += try env.jsonl([[
                "timestamp": fork, "model": "gpt-5.4",
                "usage": ["prompt_tokens": bare, "completion_tokens": 0],
            ]])
        }
        if split {
            siblingRecords += try env.jsonl([["type": "padding", "text": String(repeating: "x", count: 1200)]])
        }
        let sibling = try write("sibling", contents: siblingRecords, archived: archiveSibling)

        var partial = try fixture.scan(pass: 1, slice: 1024)
        if split {
            let first = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
            #expect(first.files[sibling.path]?.codexScanComplete == false)
            let waiting = CostUsageScanner.codexPathKey(folder.appendingPathComponent("child.jsonl"))
            #expect(first.codexActiveLookbackState?.pendingFilePaths.contains(waiting) == true)
            partial = try fixture.scan(pass: 2, slice: 1024)
        }
        #expect(partial.pending)
        let cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(cache.files[fixture.parent.path]?.codexScanComplete == false)
        #expect(cache.files[copy.path]?.hasBufferedCodexUnresolvedForkLines == true)
        #expect(cache.files[copy.path]?.forkBaselineDependencyKey == nil)
        #expect(cache.files[copy.path]?.days.isEmpty == true)
        if archiveSibling {
            #expect(cache.files[sibling.path]?.hasBufferedCodexForkRetryLines == true)
            #expect(cache.files[sibling.path]?.forkBaselineDependencyKey == nil)
            #expect((cache.files[sibling.path]?.codexRows?.first?.input ?? 0) == bare)
            #expect(partial.report.summary?.totalTokens == 260 + bare)
            // Same path, session, lineage and length. The saved frame still owns the original 130.
            _ = try write(
                "sibling",
                contents: siblingRecords.replacingOccurrences(of: "130", with: "930"),
                archived: true)
        } else {
            #expect(cache.files[sibling.path]?.codexForkAccountingState?.inheritedTotals?.input == 100)
            #expect(cache.files[sibling.path]?.hasPartialCodexParent == true)
            #expect(cache.files[sibling.path]?.days[fixture.dayKey]?["gpt-5.4"] == [30, 0, 0])
            #expect(partial.report.summary?.totalTokens == 290)
        }

        var complete = partial
        for pass in (split ? 3 : 2)...16 where complete.pending {
            complete = try fixture.scan(pass: pass, slice: 1024)
            #expect((complete.report.summary?.totalTokens ?? 0) <= 310 + bare)
        }
        #expect(!complete.pending)
        let final = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let independent = try #require(final.files[sibling.path])
        let child = try #require(final.files[folder.appendingPathComponent("child.jsonl").path])
        #expect(child.codexForkAccountingState?.inheritedTotals?.input == (late ? 120 : 100))
        #expect(!independent.hasPartialCodexParent)
        if !subagent {
            #expect(independent.codexForkAccountingState?.inheritedTotals?.input == (late ? 120 : 100))
        }
        #expect(independent.days[fixture.dayKey]?["gpt-5.4"] == [(late ? 10 : 30) + bare, 0, 0])
        if bare > 0 {
            if !subagent {
                #expect(independent.codexRows?.map(\.input) == [10, 7])
                #expect(independent.codexRows?.compactMap(\.eventIndex) == [0, 1])
            }
            _ = try write("another-copy", contents: siblingRecords, archived: true)
        }
        #expect(complete.report.summary?.totalTokens == (late ? 270 : 310) + bare)
        #expect(try fixture.scan(pass: 20, slice: 0).report.summary?.totalTokens == (late ? 270 : 310) + bare)
    }

    @Test(arguments: [false, true], [false, true])
    func `rewriting a fork owner with the same session ID recovers shared requests from its copy`(
        inPlace: Bool, copyFirst: Bool) throws
    {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fixture = try Fixture(env: env)
        let folder = fixture.parent.deletingLastPathComponent()
        let child = folder.appendingPathComponent("child.jsonl")
        let copy = folder.appendingPathComponent("copy.jsonl")
        #expect(try fixture.scan(pass: 0, slice: 0).report.summary?.totalTokens == 260)
        let prefix = try Data(contentsOf: child)
        let tail = try env.jsonl([Fixture.token(env, day: fixture.day, input: 270, second: 41)])
        try (prefix + Data(tail.utf8)).write(to: copy)
        try FileManager.default.setAttributes(
            [.modificationDate: fixture.day.addingTimeInterval(-1)], ofItemAtPath: copy.path)
        #expect(try fixture.scan(pass: 1, slice: 0).report.summary?.totalTokens == 270)
        let prior = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(prior.files[copy.path]?.codexRows?.count == 1)
        let firstLines = try String(contentsOf: child, encoding: .utf8)
            .split(separator: "\n").prefix(2).joined(separator: "\n") + "\n"
        if inPlace {
            let stamp = CostUsageScanner.codexFileMetadata(fileURL: child)
            let kept = try #require(String(data: prefix, encoding: .utf8)).split(separator: "\n").prefix(9)
            var shorter = Data(kept.joined(separator: "\n").utf8)
            shorter.append(0x0A)
            let padding = Data("{\"type\":\"padding\"}".utf8)
            shorter.append(padding)
            shorter.append(Data(repeating: 0x20, count: prefix.count - shorter.count - 1))
            shorter.append(0x0A)
            let writer = try FileHandle(forWritingTo: child)
            try writer.write(contentsOf: shorter)
            try writer.close()
            let current = CostUsageScanner.codexFileMetadata(fileURL: child)
            #expect(current.fileId == stamp.fileId)
            #expect(current.size == stamp.size)
        } else {
            try Data(firstLines.utf8).write(to: child, options: .atomic)
        }
        try FileManager.default.setAttributes(
            [.modificationDate: fixture.day.addingTimeInterval(copyFirst ? -3 : 80)], ofItemAtPath: child.path)
        let slice: Int64 = inPlace ? 1024 : 0
        var restored = try fixture.scan(pass: 2, slice: slice)
        for pass in 3...24 where restored.pending {
            restored = try fixture.scan(pass: pass, slice: slice)
        }
        #expect(!restored.pending)
        #expect(restored.report.summary?.totalTokens == 270)
        let saved = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(saved.files.values.filter { $0.sessionId == "child" }
            .compactMap { $0.codexRows?.count }.reduce(0, +) == 17)
        #expect(try fixture.scan(pass: 25, slice: slice).report.summary?.totalTokens == 270)
    }

    @Test(arguments: [false, true])
    func `a reused path retains earlier billed rows under the former session identity`(standalone: Bool) throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fixture = try Fixture(env: env, outsideCount: 16)
        let earlier = fixture.day.addingTimeInterval(-2 * 86400)
        let child = fixture.parent.deletingLastPathComponent().appendingPathComponent("child.jsonl")
        if standalone {
            let metadata: [String: Any] = ["type": "session_meta", "payload": ["id": "child"]]
            let rows = (1...16).map { Fixture.token(env, day: earlier, input: $0 * 10, second: $0 + 3) }
            try Data(env.jsonl([metadata] + rows).utf8).write(to: child, options: .atomic)
            try FileManager.default.setAttributes([.modificationDate: fixture.day], ofItemAtPath: child.path)
        }
        let original = try Data(contentsOf: child)
        #expect(try fixture.scan(pass: 0, slice: 0, since: earlier).report.summary?.totalTokens == 260)
        var priced = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        var previousRows = try #require(priced.files[child.path]?.codexRows)
        previousRows[0].pricingMode = "priority"
        previousRows[0].pricingModel = "gpt-5.4"
        priced.files[child.path]?.codexRows = previousRows
        #expect(!CostUsageStoreAccess.replace(
            cacheRoot: env.cacheRoot, home: env.codexStoreHome, cache: priced).catchUpRequired)
        let persisted = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let oldRows = try #require(persisted.files[child.path]?.codexRows)
        let replacement = try env.jsonl([
            ["type": "session_meta", "payload": ["id": "standalone"]],
            Fixture.token(env, day: fixture.day, input: 390, second: 60),
        ])
        try Data(replacement.utf8).write(to: child, options: .atomic)
        try FileManager.default.setAttributes(
            [.modificationDate: fixture.day.addingTimeInterval(80)], ofItemAtPath: child.path)
        #expect(try fixture.scan(pass: 1, slice: 0).report.summary?.totalTokens == 490)
        let saved = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(saved.files[child.path]?.sessionId == "standalone")
        #expect(saved.files[child.path]?.codexRows?.first?.pricingMode == "standard")
        let former = try #require(saved.files.first { $0.value.sessionId == "child" })
        #expect(former.value.isRetainedCodexHistory)
        #expect(former.value.codexRows == oldRows)
        #expect(former.value.codexRows?.count == 16)
        #expect(former.value.codexTokenSnapshots == nil)
        #expect(former.value.codexTokenIndexAnchor == nil)
        #expect(former.value.codexForkAccountingState == nil)
        #expect(!FileManager.default.fileExists(atPath: former.key))
        #expect(try fixture.scan(pass: 2, slice: 0).report.summary?.totalTokens == 490)
        #expect(try fixture.scan(pass: 3, slice: 0, since: earlier).report.summary?.totalTokens == 650)
        let returned = child.deletingLastPathComponent().appendingPathComponent("returned.jsonl")
        try original.write(to: returned)
        try FileManager.default.setAttributes(
            [.modificationDate: fixture.day.addingTimeInterval(81)], ofItemAtPath: returned.path)
        #expect(try fixture.scan(pass: 4, slice: 0, since: earlier).report.summary?.totalTokens == 650)
        let tail = try env.jsonl([Fixture.token(
            env, day: fixture.day, input: standalone ? 170 : 270, second: 82)])
        try (original + Data(tail.utf8)).write(to: returned)
        try FileManager.default.setAttributes(
            [.modificationDate: fixture.day.addingTimeInterval(82)], ofItemAtPath: returned.path)
        #expect(try fixture.scan(pass: 5, slice: 0, since: earlier).report.summary?.totalTokens == 660)
        try FileManager.default.removeItem(at: returned)
        let reset = try fixture.scan(pass: 6, slice: 0, since: earlier, forceRescan: true)
        #expect(reset.report.summary?.totalTokens == 490)
        let rebuilt = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(!rebuilt.files.values.contains { $0.isRetainedCodexHistory })
    }
}

extension CostUsageForkBaselineReuseTests {
    @Test(arguments: [false, true], [false, true])
    func `nested forks advance across repeated root growth in either scan order`(
        initiallyComplete: Bool, leafFirst: Bool) throws
    {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fixture = try Fixture(env: env)
        _ = try fixture.scan(pass: 0, slice: 0)
        let leaf = try fixture.writeGrandchild(cutoff: 20)
        _ = try fixture.scan(pass: 1, slice: initiallyComplete ? 0 : 1024)
        var saved = try fixture.readGrandchild(leaf)
        let original = saved.size
        #expect(original > 3072)
        // A buffered fork may get another slice once its parent is available in the same refresh.
        // Measure subsequent progress from the actual persisted checkpoint.
        let initialOffset = try #require(saved.parsedBytes)
        #expect(saved.codexScanComplete == initiallyComplete)
        #expect(saved.codexTokenIndexAnchor?.indexedBytes == initialOffset)
        if initiallyComplete {
            #expect(initialOffset == original)
        } else {
            #expect(initialOffset == 1024 || initialOffset == 2048)
        }
        #expect(saved.codexForkAccountingState?.inheritedTotals?.input == 260)

        // The leaf has new work of its own while its root changes on every pass.
        try fixture.append(Fixture.token(env, day: fixture.day, input: 310, second: 25), to: leaf)
        let stamp = fixture.day.addingTimeInterval(leafFirst ? 50 : -2)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: leaf.path)
        for pass in 1...7 {
            try fixture.appendParent(input: 100 + pass * 10, second: 30 + pass)
            if leafFirst {
                try FileManager.default.setAttributes(
                    [.modificationDate: fixture.day.addingTimeInterval(-1)], ofItemAtPath: fixture.parent.path)
            }
            let previous = try #require(saved.parsedBytes)
            let priorKey = try #require(saved.forkBaselineDependencyKey)
            let result = try fixture.scan(pass: pass + 1, slice: 1024)
            saved = try fixture.readGrandchild(leaf)
            let key = try #require(saved.forkBaselineDependencyKey)
            let parentKey = try #require(result.child.forkBaselineDependencyKey)
            #expect(key != priorKey)
            #expect(key.hasSuffix("|inherited|" + parentKey))
            let target = previous < original ? original : saved.size
            #expect(saved.parsedBytes == min(previous + 1024, target))
            #expect(saved.codexTokenIndexAnchor?.indexedBytes == saved.parsedBytes)
            #expect(saved.codexForkAccountingState?.inheritedTotals?.input == 260)
            if pass == 7 {
                #expect(saved.size > original)
                #expect(saved.parsedBytes == saved.size)
                #expect(saved.codexScanComplete == true)
                #expect(!result.pending)
                #expect(result.report.summary?.totalTokens == 380)
            }
        }
        #expect(saved.days[fixture.dayKey]?["gpt-5.4"] == [50, 0, 0])
    }

    @Test
    func `buffered nested forks replay parent first after a timestamp-only change to the middle file`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fixture = try Fixture(env: env)
        let leaf = try fixture.writeGrandchild(cutoff: 20)
        let middle = leaf.deletingLastPathComponent().appendingPathComponent("child.jsonl")
        #expect(try fixture.scan(pass: 0, slice: 0).report.summary?.totalTokens == 300)
        // An upgraded store has no append context. After the first pass, exercise native checkpoints.
        var cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        for url in [middle, leaf] {
            cache.files[url.path]?.codexForkAccountingState?.appendContext = nil
        }
        _ = CostUsageStoreAccess.replace(cacheRoot: env.cacheRoot, home: env.codexStoreHome, cache: cache)
        for (pass, root, total) in [(1, 120, 303), (2, 140, 306), (3, 170, 310)] {
            try fixture.appendParent(input: root, second: 30 + pass)
            try fixture.append(Fixture.token(env, day: fixture.day, input: total, second: 23 + pass), to: leaf)
            for (index, file) in [fixture.parent, middle, leaf].enumerated() {
                let date = fixture.day.addingTimeInterval(Double(pass * 10 + index))
                try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
            }
            let result = try fixture.scan(pass: pass, slice: 8192)
            let saved = try fixture.readGrandchild(leaf)
            #expect(!result.pending)
            #expect(result.report.summary?.totalTokens == root + total - 100)
            #expect(saved.parsedBytes == saved.size)
            #expect(!saved.hasBufferedCodexForkRetryLines)
            #expect(saved.codexRows?.count == 2 + pass)
        }
        #expect(try fixture.scan(pass: 4, slice: 8192).report.summary?.totalTokens == 380)
    }

    @Test
    func `a late root event changes a grandchild forked before the middle session spent anything`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fixture = try Fixture(env: env)
        _ = try fixture.scan(pass: 0, slice: 0)
        let leaf = try fixture.writeGrandchild(cutoff: 2)
        _ = try fixture.scan(pass: 1, slice: 0)
        let before = try fixture.readGrandchild(leaf)
        #expect(before.codexForkAccountingState?.inheritedTotals?.input == 100)
        try fixture.appendPadding()
        try fixture.appendParent(input: 105, second: 1)
        var result = try fixture.scan(pass: 2, slice: 1024)
        #expect(result.pending)
        let waiting = try fixture.readGrandchild(leaf)
        #expect(waiting.forkBaselineDependencyKey == before.forkBaselineDependencyKey)
        #expect(waiting.parsedBytes == before.parsedBytes)
        for pass in 3...24 where result.pending {
            result = try fixture.scan(pass: pass, slice: 1024)
        }
        #expect(!result.pending)
        let after = try fixture.readGrandchild(leaf)
        #expect(after.codexForkAccountingState?.inheritedTotals?.input == 105)
        #expect(after.days[fixture.dayKey]?["gpt-5.4"] == [195, 0, 0])
        #expect(result.report.summary?.totalTokens == 455)
    }

    @Test
    func `a last-only middle append advances the raw counter inherited by a nested fork`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fixture = try Fixture(env: env)
        _ = try fixture.scan(pass: 0, slice: 0)
        let leaf = try fixture.writeGrandchild(cutoff: 20)
        _ = try fixture.scan(pass: 1, slice: 0)
        let middle = leaf.deletingLastPathComponent().appendingPathComponent("child.jsonl")
        let event: [String: Any] = [
            "type": "event_msg", "timestamp": env.isoString(for: fixture.day.addingTimeInterval(20)),
            "payload": ["type": "token_count", "info": [
                "model": "gpt-5.4",
                "last_token_usage": ["input_tokens": 10, "cached_input_tokens": 0, "output_tokens": 0],
            ]],
        ]
        try fixture.append(event, to: middle)
        let result = try fixture.scan(pass: 2, slice: 0)
        let saved = try fixture.readGrandchild(leaf)
        #expect(saved.codexForkAccountingState?.inheritedTotals?.input == 270)
        #expect(saved.days[fixture.dayKey]?["gpt-5.4"] == [30, 0, 0])
        #expect(result.report.summary?.totalTokens == 300)
        #expect(!result.pending)
    }

    @Test(arguments: [false, true])
    func `a fork append preserves the day of a timestamp-less response across store reads`(
        olderPartial: Bool) throws
    {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fixture = try Fixture(env: env)
        let middle = fixture.parent.deletingLastPathComponent().appendingPathComponent("child.jsonl")
        try fixture.append([
            "timestamp": env.isoString(for: fixture.day.addingTimeInterval(30)),
            "response": ["usage": ["input_tokens": 7, "output_tokens": 3]],
        ], to: middle)
        let limit = try Int64(Data(contentsOf: middle).count)
        let response = ["result": ["usage": ["input_tokens": 5, "output_tokens": 1]]]
        if olderPartial { try fixture.append(response, to: middle) }
        try FileManager.default.setAttributes([.modificationDate: fixture.day], ofItemAtPath: middle.path)
        let seed = try fixture.scan(pass: 0, slice: olderPartial ? limit : 0)
        #expect(seed.child.codexScanComplete == !olderPartial)
        if olderPartial {
            var cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
            cache.files[middle.path]?.codexForkAccountingState?.appendContext = nil
            _ = CostUsageStoreAccess.replace(cacheRoot: env.cacheRoot, home: env.codexStoreHome, cache: cache)
        } else {
            #expect(seed.report.summary?.totalTokens == 270)
            try fixture.append(response, to: middle)
        }
        let next = try fixture.scan(pass: 1, slice: olderPartial ? 0 : 1024)
        #expect(next.child.codexScanComplete == true)
        #expect(next.report.summary?.totalTokens == 276)
    }
}

extension CostUsageForkBaselineReuseTests {
    @Test
    func `reassigning the surviving fork during recovery preserves its earlier unique request`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fixture = try Fixture(env: env)
        let earlier = fixture.day.addingTimeInterval(-2 * 86400)
        let earlyKey = CostUsageScanner.CostUsageDayRange.dayKey(from: earlier)
        let folder = fixture.parent.deletingLastPathComponent()
        let owner = folder.appendingPathComponent("child.jsonl")
        let copy = folder.appendingPathComponent("rollout-copy.jsonl")
        #expect(try fixture.scan(pass: 0, slice: 0, since: earlier).report.summary?.totalTokens == 260)
        try FileManager.default.copyItem(at: owner, to: copy)
        try fixture.append(Fixture.token(env, day: earlier, input: 270, second: 41), to: copy)
        try FileManager.default.setAttributes(
            [.modificationDate: fixture.day.addingTimeInterval(-1)], ofItemAtPath: copy.path)
        #expect(try fixture.scan(pass: 1, slice: 0, since: earlier).report.summary?.totalTokens == 270)
        let seed = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let oldRows = try #require(seed.files[copy.path]?.codexRows)
        #expect(oldRows.count == 1)
        #expect(oldRows.first?.day == earlyKey)

        // Pruning the owner widens recovery. The replacement must still respect the one-day request.
        let replacement = try env.jsonl([
            ["type": "session_meta", "payload": ["id": "standalone"]],
            Fixture.token(env, day: fixture.day, input: 390, second: 60),
        ])
        try Data(replacement.utf8).write(to: copy, options: .atomic)
        // Keep the owner alive during replacement so its inode cannot be recycled for the new file.
        try FileManager.default.removeItem(at: owner)
        #expect(try fixture.scan(pass: 2, slice: 0).report.summary?.totalTokens == 490)
        let saved = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(saved.files[owner.path] == nil)
        #expect(saved.files[copy.path]?.sessionId == "standalone")
        #expect(saved.files[copy.path]?.codexRows?.count == 1)
        let former = try #require(saved.files.values.first { $0.sessionId == "child" })
        #expect(former.isRetainedCodexHistory)
        #expect(former.codexRows == oldRows)
        #expect(former.codexStandardTokens?[earlyKey] == seed.files[copy.path]?.codexStandardTokens?[earlyKey])
        #expect(try fixture.scan(pass: 3, slice: 0, since: earlier).report.summary?.totalTokens == 500)
    }

    @Test(arguments: [1024, 8192] as [Int64])
    func `a narrow fork recovery retains earlier requests across buffered replay and reopen`(slice: Int64) throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fixture = try Fixture(env: env, outsideCount: 10)
        let earlier = fixture.day.addingTimeInterval(-2 * 86400)
        let earlyKey = CostUsageScanner.CostUsageDayRange.dayKey(from: earlier)
        let folder = fixture.parent.deletingLastPathComponent()
        let owner = folder.appendingPathComponent("child.jsonl")
        let copy = folder.appendingPathComponent("rollout-copy.jsonl")
        let seed = try fixture.scan(pass: 0, slice: 0, since: earlier)
        #expect(seed.report.summary?.totalTokens == 260)
        try FileManager.default.copyItem(at: owner, to: copy)
        try fixture.append(Fixture.token(env, day: fixture.day, input: 270, second: 41), to: copy)
        try FileManager.default.setAttributes(
            [.modificationDate: fixture.day.addingTimeInterval(-1)], ofItemAtPath: copy.path)
        #expect(try fixture.scan(pass: 1, slice: 0, since: earlier).report.summary?.totalTokens == 270)
        let stored = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(stored.files[copy.path]?.codexRows?.count == 1)

        // Visit the survivor before the parent so a buffered retry also has to restore earlier days.
        try FileManager.default.removeItem(at: owner)
        try fixture.appendParent(input: 120, second: 31)
        try FileManager.default.setAttributes(
            [.modificationDate: fixture.day.addingTimeInterval(50)], ofItemAtPath: copy.path)
        var narrow = try fixture.scan(pass: 2, slice: slice)
        if slice == 1024 {
            #expect(narrow.pending)
            #expect(narrow.child.codexScanComplete == false)
        }
        for pass in 3...12 where narrow.pending {
            narrow = try fixture.scan(pass: pass, slice: slice)
        }
        #expect(!narrow.pending)
        #expect(narrow.report.summary?.totalTokens == 190)
        #expect(narrow.child.days[earlyKey] == seed.child.days[earlyKey])
        #expect(narrow.child.codexStandardTokens?[earlyKey] == seed.child.codexStandardTokens?[earlyKey])
        #expect(narrow.child.codexRows?.filter { $0.day == earlyKey }.count == 10)
        #expect(narrow.child.parsedBytes == narrow.child.size)
        let reopened = try fixture.scan(pass: 13, slice: slice, since: earlier)
        #expect(reopened.report.summary?.totalTokens == 290)
        #expect(reopened.child.codexRows?.count == 17)
    }

    @Test
    func `an older archive recovers current fork rows and preserves its explicitly unpriced tail`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fixture = try Fixture(env: env, readArchives: true)
        let owner = fixture.parent.deletingLastPathComponent().appendingPathComponent("child.jsonl")
        _ = try fixture.scan(pass: 0, slice: 0)
        let contents = try String(contentsOf: owner, encoding: .utf8)
            + env.jsonl([Fixture.token(env, day: fixture.day, input: 270, second: 41)])
        let copy = try env.writeCodexSessionFile(
            day: fixture.day.addingTimeInterval(-3 * 86400), filename: "rollout-2026-08-29.jsonl", contents: contents)
        try FileManager.default.setAttributes(
            [.modificationDate: fixture.day.addingTimeInterval(-1)], ofItemAtPath: copy.path)
        #expect(try fixture.scan(pass: 1, slice: 0).report.summary?.totalTokens == 270)
        var cached = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        var tail = try #require(cached.files[copy.path]?.codexRows?.first)
        #expect(cached.files[copy.path]?.codexRows?.count == 1)
        tail.unpricedTokens = 10
        tail.pricingMode = nil
        tail.pricingModel = nil
        cached.files[copy.path]?.codexRows = [tail]
        _ = CostUsageStoreAccess.replace(cacheRoot: env.cacheRoot, home: env.codexStoreHome, cache: cached)
        try CostUsageArchivedRolloutTests.frame(contents).write(to: copy.appendingPathExtension("zst"))
        try FileManager.default.removeItem(at: copy)
        try FileManager.default.removeItem(at: owner)
        #expect(try fixture.scan(pass: 2, slice: 1024).pending)
        #expect(try fixture.scan(pass: 3, slice: 1024).pending)
        let partial = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(partial.files[copy.path]?.codexScanComplete == false)
        #expect(partial.files[copy.path]?.codexScanFileId == "zstd:partial")
        #expect(partial.files[copy.path]?.codexRows?.first?.unpricedTokens == 10)
        fixture.archives?.discard()
        var result = try fixture.scan(pass: 4, slice: 1024)
        for pass in 5...18 where result.pending {
            result = try fixture.scan(pass: pass, slice: 1024)
        }
        #expect(!result.pending)
        #expect(result.report.summary?.totalTokens == 270)
        let saved = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let archive = try #require(saved.files[copy.path])
        #expect(archive.codexScanComplete == true)
        #expect(archive.codexRows?.count == 17)
        #expect(archive.codexRows?.first { $0.eventIndex == tail.eventIndex }?.unpricedTokens == 10)
        let reopened = try fixture.scan(pass: 19, slice: 0)
        #expect(reopened.report.summary?.totalTokens == 270)
        #expect(reopened.report.data.first?.unpricedRequestCount == 1)
    }
}
