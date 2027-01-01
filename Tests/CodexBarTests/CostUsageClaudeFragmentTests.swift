import Foundation
import Testing
@testable import CodexBarCore

@Suite(.serialized)
struct CostUsageClaudeFragmentTests {
    private final class Directory {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        deinit { try? FileManager.default.removeItem(at: self.url) }
    }

    private let directory = Directory()

    private func encode(_ memo: CostUsageClaudeFragments, _ cache: CostUsageClaudeCache, at url: URL) throws -> Data {
        try FileManager.default.createDirectory(at: self.directory.url, withIntermediateDirectories: true)
        let target = self.directory.url.appendingPathComponent(url.lastPathComponent)
            .standardizedFileURL.resolvingSymlinksInPath()
        let (header, files) = try cache.split()
        #expect(try memo.save(header: header, values: files, at: target) != nil)
        // The saving instance answers from memory; a fresh one has to read the stored shards.
        let results = try [memo, CostUsageClaudeFragments()].map { fragments in
            let loaded = try fragments.load(at: target) { data in
                try JSONDecoder().decode(CostUsageClaudeCache.self, from: data).split()
            }
            var result: CostUsageClaudeCache = loaded.0
            result.join(loaded.1)
            return try self.encoder.encode(result)
        }
        #expect(results[0] == results[1])
        return results[1]
    }

    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private static let strings = [
        "", "caf\u{e9}", "cafe\u{301}", "e\u{301}z", "z", "\u{e000}", "😀", "a10", "a2", "A", "a",
        "quot\"slash/\\\n\t\u{0}", "files", "{\"files\":{}}", "👩🏽‍💻",
    ]

    private func file(_ number: Int) -> CostUsageFileUsage {
        let string = Self.strings[number % Self.strings.count]
        let row = CostUsageScanner.ClaudeUsageRow(
            dayKey: string,
            model: string,
            sessionId: number.isMultiple(of: 2) ? nil : string,
            messageId: string,
            requestId: number.isMultiple(of: 3) ? nil : string,
            timestampUnixMs: number.isMultiple(of: 2) ? nil : Int64.min + Int64(number),
            isSidechain: number.isMultiple(of: 2),
            pathRole: number.isMultiple(of: 2) ? .parent : .subagent,
            input: Int.max - number,
            cacheRead: -number,
            cacheCreate: number,
            cacheCreate1h: number,
            output: number,
            costNanos: -number,
            costPriced: number.isMultiple(of: 3) ? nil : false,
            isIncomplete: number.isMultiple(of: 2) ? nil : true)
        return CostUsageFileUsage(
            mtimeUnixMs: 1,
            size: 1,
            days: [string: [string: [number, -number, Int.max]]],
            parsedBytes: 1,
            lastModel: string,
            sessionId: string,
            claudeRows: number.isMultiple(of: 7) ? nil : [row])
    }

    @Test(arguments: [UInt64(7), 42, 20_260_930])
    func `randomized incremental encodes are byte identical`(seed: UInt64) throws {
        let memo = CostUsageClaudeFragments()
        let url = URL(fileURLWithPath: "/synthetic/\(seed).json")
        var cache = CostUsageClaudeCache()
        var previous: [Data: Data] = [:]
        var random = seed
        for step in 0..<60 {
            random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let index = Int(random % UInt64(Self.strings.count))
            let path = Self.strings[index]
            if step.isMultiple(of: 11) {
                cache.usage.files = [:]
            } else if step.isMultiple(of: 4) {
                cache.usage.files.removeValue(forKey: path)
            } else {
                cache.usage.files[path] = self.file(index + step)
            }
            cache.usage.days = [:]
            if !step.isMultiple(of: 2) {
                cache.usage.days["files"] = [:]
                cache.usage.days[path] = [path: [-step]]
            }
            cache.usage.roots = step.isMultiple(of: 3) ? nil : [path: Int64.min]
            cache.sourceFileIDs = [path: Self.strings[(index + 1) % Self.strings.count]]
            let numbers = [1e-200, -1.25, 1e200, -0.0, Double.leastNonzeroMagnitude]
            let report = CostUsageDailyReport(
                data: [.init(
                    date: path,
                    inputTokens: nil,
                    outputTokens: nil,
                    totalTokens: nil,
                    costUSD: numbers[step % numbers.count],
                    modelsUsed: nil,
                    modelBreakdowns: nil)],
                summary: nil)
            cache.usage.codexPreviousReport = step.isMultiple(of: 2) ? nil : CostUsageCodexPreviousReport(
                report: report, cache: cache.usage, reportSinceKey: path, reportUntilKey: path)
            var current: [Data: Data] = [:]
            for (key, file) in cache.usage.files {
                try current[self.encoder.encode(key)] = try self.encoder.encode(file)
            }
            let changed = current.filter { previous[$0.key] != $0.value }.count
            let recorder = CostUsageScanner.ClaudeScanWorkRecorder()
            let actual = try CostUsageScanner.withClaudeScanWorkRecorderForTesting(recorder) {
                try self.encode(memo, cache, at: url)
            }
            #expect(try actual == (self.encoder.encode(cache)), "seed=\(seed) step=\(step)")
            #expect(changed == 0 || recorder.snapshot().fragmentEncodes > 0)
            previous = current
        }
    }

    @Test
    func `equal metadata and canonically equal strings never hide byte changes`() throws {
        let memo = CostUsageClaudeFragments()
        let url = URL(fileURLWithPath: "/synthetic/unicode.json")
        var cache = CostUsageClaudeCache()
        cache.usage.files["caf\u{e9}"] = self.file(1)
        _ = try self.encode(memo, cache, at: url)
        let initial = try self.encoder.encode(cache)
        // Round-trip replacement reaches every row string and metadata without changing counts or stat fields.
        let source = try #require(String(data: initial, encoding: .utf8))
        cache = try JSONDecoder().decode(
            CostUsageClaudeCache.self,
            from: Data(source.replacingOccurrences(of: "caf\u{e9}", with: "cafe\u{301}").utf8))
        let recorder = CostUsageScanner.ClaudeScanWorkRecorder()
        let actual = try CostUsageScanner.withClaudeScanWorkRecorderForTesting(recorder) {
            try self.encode(memo, cache, at: url)
        }
        #expect(actual != initial)
        #expect(try actual == (self.encoder.encode(cache)))
        #expect(recorder.snapshot().fragmentEncodes > 0)
        // Independently change each compact row field while all metadata and counts remain identical.
        for field in ["d", "m", "s", "i", "r", "t", "b", "p", "in", "cr", "cc", "ch", "out", "c", "priced", "partial"] {
            var object = try #require(JSONSerialization.jsonObject(with: self.encoder.encode(cache)) as? [String: Any])
            var files = try #require(object["files"] as? [String: [String: Any]])
            let key = try #require(files.keys.first)
            var file = try #require(files[key])
            var rows = try #require(file["claudeRows"] as? [[String: Any]])
            switch field {
            case "d", "m", "s", "i", "r": rows[0][field] = "caf\u{e9}"
            case "b", "priced", "partial": rows[0][field] = !(rows[0][field] as? Bool ?? false)
            case "p": rows[0][field] = "parent"
            default: rows[0][field] = 42
            }
            file["claudeRows"] = rows
            files[key] = file
            object["files"] = files
            cache = try JSONDecoder().decode(
                CostUsageClaudeCache.self,
                from: JSONSerialization.data(withJSONObject: object))
            let change = CostUsageScanner.ClaudeScanWorkRecorder()
            let data = try CostUsageScanner.withClaudeScanWorkRecorderForTesting(change) {
                try self.encode(memo, cache, at: url)
            }
            #expect(try data == (self.encoder.encode(cache)))
            #expect(change.snapshot().fragmentEncodes > 0, "field=\(field)")
        }
    }

    @Test
    func `packed rows are smaller and every damaged shard is rejected`() throws {
        var cache = CostUsageClaudeCache()
        for (index, key) in Self.strings.enumerated() {
            cache.usage.files[key] = self.file(index)
        }
        let (_, files) = try cache.split()
        let shard = try CostUsageClaudeCache.File.encodeShard(files, encoder: self.encoder)
        #expect(try CostUsageClaudeCache.File.decodeShard(shard, decoder: JSONDecoder()) == files)
        for count in 0..<shard.count {
            #expect(throws: (any Error).self) {
                try CostUsageClaudeCache.File.decodeShard(shard.prefix(count), decoder: JSONDecoder())
            }
        }
        #expect(throws: (any Error).self) {
            try CostUsageClaudeCache.File.decodeShard(shard + [0], decoder: JSONDecoder())
        }
        let response = CostUsageScanner.ClaudeUsageRow(
            dayKey: "2026-01-01",
            model: "claude-sonnet-4-5",
            sessionId: UUID().uuidString,
            messageId: "msg_01AbCdEfGhIjKlMnOpQrStUv",
            requestId: "req_011AbCdEfGhIjKlMnOpQrStUv",
            timestampUnixMs: 1_780_000_000_000,
            isSidechain: false,
            pathRole: .parent,
            input: 12,
            cacheRead: 84211,
            cacheCreate: 1204,
            cacheCreate1h: 0,
            output: 512,
            costNanos: 34_120_000,
            costPriced: true)
        let usage = CostUsageFileUsage(
            mtimeUnixMs: 1, size: 1, days: [:], claudeRows: Array(repeating: response, count: 1000))
        let file = try CostUsageClaudeCache.File(
            usage: usage, sourceID: "1", sourceKey: "a", encoder: self.encoder)
        let packed = try CostUsageClaudeCache.File.encodeShard(["a": file], encoder: self.encoder)
        #expect(try packed.count * 5 < self.encoder.encode(["a": file]).count * 2)
    }

    @Test
    func `encoder supplies adversarial key order and escaping`() throws {
        let memo = CostUsageClaudeFragments()
        var cache = CostUsageClaudeCache()
        for (index, key) in Self.strings.enumerated() {
            cache.usage.files[key] = self.file(index)
        }
        let keys = ["é", "e\u{301}z", "z"]
        #expect(keys.sorted() != keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) })
        #expect(try self.encode(memo, cache, at: URL(fileURLWithPath: "/synthetic/order"))
            == self.encoder.encode(cache))
    }
}

extension CostUsageClaudeFragmentTests {
    @Test
    func `saved snapshots release encoded header storage while reusing decoded values`() throws {
        try FileManager.default.createDirectory(at: self.directory.url, withIntermediateDirectories: true)
        let url = self.directory.url.appendingPathComponent("header-storage.json")
            .standardizedFileURL.resolvingSymlinksInPath()
        let fragments = CostUsageClaudeFragments()
        let storage = HeaderStorage()
        let trackHeader: @Sendable (Data) -> Data = { storage.track($0) }
        let header = String(repeating: "fixture-🦞", count: 4096)
        let values = ["/synthetic/project/session": CostUsageClaudeFileStamp(
            fileID: "1", size: 1, modifiedSeconds: 1, modifiedNanoseconds: 0)]
        let headerBytes = try self.encoder.encode(header)
        let stamp = try autoreleasepool {
            try CostUsageClaudeFragments.$encodedHeaderStorageForTesting.withValue(trackHeader) {
                try fragments.save(header: header, values: values, at: url)
            }
        }
        #expect(stamp != nil)
        #expect(storage.snapshot().allocated == headerBytes.count)
        #expect(storage.snapshot().retained == 0)
        let before = try Data(contentsOf: url)

        let work = CostUsageScanner.ClaudeScanWorkRecorder()
        let cached: (String, [String: CostUsageClaudeFileStamp]) = try CostUsageScanner
            .withClaudeScanWorkRecorderForTesting(work) {
                try fragments.load(at: url) { _ in throw CocoaError(.fileReadCorruptFile) }
            }
        #expect(cached.0.utf8.elementsEqual(header.utf8))
        #expect(cached.1 == values)
        #expect(work.persistenceSnapshot().reads == 0)

        try autoreleasepool {
            try CostUsageClaudeFragments.$encodedHeaderStorageForTesting.withValue(trackHeader) {
                _ = try CostUsageScanner.withClaudeScanWorkRecorderForTesting(work) {
                    try fragments.save(header: cached.0, values: cached.1, at: url)
                }
            }
        }
        #expect(storage.snapshot().allocated == 2 * headerBytes.count)
        #expect(storage.snapshot().retained == 0)
        #expect(work.persistenceSnapshot().reads == 0)
        #expect(work.persistenceSnapshot().writes == 0)
        #expect(work.snapshot().fragmentEncodes == 0)
        #expect(CostUsageClaudeFileStamp.readPersistent(at: url) == stamp)
        #expect(try Data(contentsOf: url) == before)
    }

    /// A file list as saved up to 0.88.2, with a shard per folder.
    private struct FolderStamp: CostUsageClaudeShardValue {
        let fileID: String
        let size: Int64
        let modifiedSeconds: Int64
        let modifiedNanoseconds: Int64
    }

    @Test
    func `file lists of many folders take few files`() throws {
        try FileManager.default.createDirectory(at: self.directory.url, withIntermediateDirectories: true)
        let url = self.directory.url.appendingPathComponent("list.json").standardizedFileURL.resolvingSymlinksInPath()
        func stamp(_ size: Int) -> CostUsageClaudeFileStamp {
            CostUsageClaudeFileStamp(fileID: "1", size: Int64(size), modifiedSeconds: 1, modifiedNanoseconds: 0)
        }
        func shards() throws -> Set<String> {
            try Set(FileManager.default.contentsOfDirectory(atPath: url.path + ".fragments")).subtracting(["lock"])
        }
        func stored() throws -> [String: CostUsageClaudeFileStamp] {
            let loaded: (String, [String: CostUsageClaudeFileStamp]) = try CostUsageClaudeFragments()
                .load(at: url) { _ in throw CocoaError(.fileReadCorruptFile) }
            return loaded.1
        }
        var list = Dictionary(uniqueKeysWithValues: (0..<200).map { ("/p/\($0)/a.jsonl", stamp($0)) })
        let old = list.mapValues { _ in
            FolderStamp(fileID: "1", size: 7, modifiedSeconds: 1, modifiedNanoseconds: 0)
        }
        _ = try CostUsageClaudeFragments().save(header: "", values: old, at: url)
        #expect(try shards().count == 200)
        #expect(try stored() == list.mapValues { _ in stamp(7) })

        let fragments = CostUsageClaudeFragments()
        let _: (String, [String: CostUsageClaudeFileStamp]) = try fragments
            .load(at: url) { _ in throw CocoaError(.fileReadCorruptFile) }
        _ = try fragments.save(header: "", values: list, at: url)
        #expect(try shards().count == 1)
        #expect(try stored() == list)

        for number in 200..<3000 {
            list["/p/\(number)/a.jsonl"] = stamp(number)
        }
        _ = try fragments.save(header: "", values: list, at: url)
        let before = try shards()
        #expect(before.count == 16)
        #expect(try stored() == list)

        list["/p/5/a.jsonl"] = stamp(-1)
        _ = try fragments.save(header: "", values: list, at: url)
        #expect(try shards().subtracting(before).count == 1)
        #expect(try stored() == list)
    }

    @Test
    func `a stored report reads just the newest file list`() throws {
        try FileManager.default.createDirectory(at: self.directory.url, withIntermediateDirectories: true)
        let path = self.directory.url.appendingPathComponent("claude.json").standardizedFileURL
            .resolvingSymlinksInPath().path
        let key = CostUsageClaudeReportMemoKey(
            provider: .claude,
            providerFilter: "",
            sinceKey: "",
            untilKey: "",
            scanSinceKey: "",
            scanUntilKey: "",
            timeZoneIdentifier: "",
            roots: [],
            pricingArtifactStamp: nil)
        func store(_ size: Int64, _ memo: CostUsageClaudeReportMemo) {
            memo.store(
                provider: .claude,
                canonicalCachePath: path,
                sourceInventory: ["/p/a.jsonl": CostUsageClaudeFileStamp(
                    fileID: "1", size: size, modifiedSeconds: 1, modifiedNanoseconds: 0)],
                reportKey: key,
                report: CostUsageDailyReport(data: [], summary: nil))
        }
        func load() throws -> (size: Int64?, reads: Int) {
            let work = CostUsageScanner.ClaudeScanWorkRecorder()
            let entry = CostUsageClaudeFragments.$shared.withValue(CostUsageClaudeFragments()) {
                CostUsageScanner.withClaudeScanWorkRecorderForTesting(work) {
                    CostUsageClaudeReportMemo().entry(provider: .claude, canonicalCachePath: path)
                }
            }
            return try (#require(entry).sourceInventory["/p/a.jsonl"]?.size, work.persistenceSnapshot().reads)
        }
        let memo = CostUsageClaudeReportMemo()
        store(1, memo)
        #expect(try load() == (1, 2))
        store(2, memo)
        #expect(try load() == (2, 3))
        // A record of another report does not count.
        try FileManager.default.removeItem(atPath: path.replacing(".json", with: ".report-memo.json"))
        store(3, CostUsageClaudeReportMemo())
        #expect(try load().size == 3)
    }

    private final class HeaderStorage: @unchecked Sendable {
        private let lock = NSLock()
        private var allocated = 0
        private var released = 0

        func track(_ data: Data) -> Data {
            let pointer = UnsafeMutableRawPointer.allocate(byteCount: data.count, alignment: 1)
            data.copyBytes(to: UnsafeMutableRawBufferPointer(start: pointer, count: data.count))
            self.lock.withLock { self.allocated += data.count }
            return Data(bytesNoCopy: pointer, count: data.count, deallocator: .custom { pointer, count in
                pointer.deallocate()
                self.lock.withLock { self.released += count }
            })
        }

        func snapshot() -> (allocated: Int, retained: Int) {
            self.lock.withLock { (self.allocated, self.allocated - self.released) }
        }
    }
}
