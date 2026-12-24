import Foundation

/// Storage format of one `CostUsageClaudeFragments` shard. JSON unless a value packs itself.
protocol CostUsageClaudeShardValue: Codable, Equatable {
    /// Names the shard that holds the path when `count` paths are stored.
    static func shardGroup(of path: String, count: Int) -> Data
    static func encodeShard(_ values: [String: Self], encoder: JSONEncoder) throws -> Data
    static func decodeShard(_ data: Data, decoder: JSONDecoder) throws -> [String: Self]
}

extension CostUsageClaudeShardValue {
    static func shardGroup(of path: String, count _: Int) -> Data {
        let end = path.lastIndex(of: "/") ?? path.startIndex
        return Data(path[..<end].utf8)
    }

    static func encodeShard(_ values: [String: Self], encoder: JSONEncoder) throws -> Data {
        try encoder.encode(values)
    }

    static func decodeShard(_ data: Data, decoder: JSONDecoder) throws -> [String: Self] {
        try decoder.decode([String: Self].self, from: data)
    }
}

extension CostUsageClaudeFileStamp: CostUsageClaudeShardValue {
    /// A shard per project would mean thousands of tiny files to open at launch.
    static func shardGroup(of path: String, count: Int) -> Data {
        var shards = 1
        while shards < 32, shards * 256 < count {
            shards *= 2
        }
        let hash = path.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
        return Data([UInt8(shards), UInt8(hash % UInt32(shards))])
    }
}

/// Responses are nearly all of a transcript shard, and every refresh after a transcript change reads all of them.
/// Keep the small per-file records as JSON and pack the rows behind them:
/// magic, record length (UInt32, little endian), JSON records, then each file's rows in path order.
extension CostUsageClaudeCache.File: CostUsageClaudeShardValue {
    /// Version 2 stores compact response identities, which must never meet the full text of version 1.
    private static let magic = Data("CBCR2\n".utf8)

    private struct Records: Codable {
        var files: [String: Record]
        /// Days, models and sessions repeat across rows; rows refer to them by index.
        var strings: [String]
    }

    private struct Record: Codable {
        /// Without `claudeRows`; `rowCount` is nil when the file never had any.
        let usage: CostUsageFileUsage?
        let rowCount: Int?
        let sourceID: String?
        let sourceKey: String?
        let dayBounds: CostUsageClaudeDayBounds?
        let projectPaths: [String: String]?
    }

    private struct Flags: OptionSet {
        let rawValue: Int
        static let session = Flags(rawValue: 1 << 0)
        static let message = Flags(rawValue: 1 << 1)
        static let request = Flags(rawValue: 1 << 2)
        static let timestamp = Flags(rawValue: 1 << 3)
        static let sidechain = Flags(rawValue: 1 << 4)
        static let subagent = Flags(rawValue: 1 << 5)
        static let hasPriced = Flags(rawValue: 1 << 6)
        static let priced = Flags(rawValue: 1 << 7)
        static let hasIncomplete = Flags(rawValue: 1 << 8)
        static let incomplete = Flags(rawValue: 1 << 9)
        static let hasVertex = Flags(rawValue: 1 << 10)
        static let vertex = Flags(rawValue: 1 << 11)
        static let cacheCreate1h = Flags(rawValue: 1 << 12)
        static let cacheCreateUnknown = Flags(rawValue: 1 << 13)

        init(rawValue: Int) {
            self.rawValue = rawValue
        }

        init(_ row: CostUsageScanner.ClaudeUsageRow) {
            let present: [(Bool, Flags)] = [
                (row.sessionId != nil, .session),
                (row.messageId != nil, .message),
                (row.requestId != nil, .request),
                (row.timestampUnixMs != nil, .timestamp),
                (row.isSidechain, .sidechain),
                (row.pathRole == .subagent, .subagent),
                (row.costPriced != nil, .hasPriced),
                (row.costPriced == true, .priced),
                (row.isIncomplete != nil, .hasIncomplete),
                (row.isIncomplete == true, .incomplete),
                (row.isVertexAI != nil, .hasVertex),
                (row.isVertexAI == true, .vertex),
                (row.cacheCreate1h != nil, .cacheCreate1h),
                (row.cacheCreateUnknown != nil, .cacheCreateUnknown),
            ]
            self.rawValue = present.reduce(0) { $1.0 ? $0 | $1.1.rawValue : $0 }
        }
    }

    static func encodeShard(_ values: [String: CostUsageClaudeCache.File], encoder: JSONEncoder) throws -> Data {
        var records = Records(files: .init(minimumCapacity: values.count), strings: [])
        var rows = CostUsagePackedWriter()
        // String equality folds NFC and NFD spellings, but the stored bytes must stay exact.
        var indexes: [Data: Int] = [:]
        func index(_ string: String) -> Int {
            let key = Data(string.utf8)
            if let index = indexes[key] { return index }
            indexes[key] = records.strings.count
            records.strings.append(string)
            return records.strings.count - 1
        }
        for path in values.keys.sorted() {
            guard let file = values[path] else { continue }
            var usage = file.usage
            usage?.claudeRows = nil
            records.files[path] = Record(
                usage: usage,
                rowCount: file.usage?.claudeRows?.count,
                sourceID: file.sourceID,
                sourceKey: file.sourceKey,
                dayBounds: file.dayBounds,
                projectPaths: file.projectPaths)
            var previousTimestamp: Int64 = 0
            for row in file.usage?.claudeRows ?? [] {
                let flags = Flags(row)
                rows.append(flags.rawValue)
                rows.append(index(row.dayKey))
                rows.append(index(row.model))
                if let session = row.sessionId { rows.append(index(session)) }
                if let message = row.messageId { rows.append(message) }
                if let request = row.requestId { rows.append(request) }
                if let timestamp = row.timestampUnixMs {
                    rows.append(Int(timestamp &- previousTimestamp))
                    previousTimestamp = timestamp
                }
                for count in [row.input, row.cacheRead, row.cacheCreate, row.output, row.costNanos] {
                    rows.append(count)
                }
                if let count = row.cacheCreate1h { rows.append(count) }
                if let count = row.cacheCreateUnknown { rows.append(count) }
            }
        }
        let header = try encoder.encode(records)
        var data = Self.magic
        data.reserveCapacity(Self.magic.count + 4 + header.count + rows.bytes.count)
        withUnsafeBytes(of: UInt32(header.count).littleEndian) { data.append(contentsOf: $0) }
        data.append(header)
        data.append(contentsOf: rows.bytes)
        return data
    }

    static func decodeShard(_ data: Data, decoder: JSONDecoder) throws -> [String: CostUsageClaudeCache.File] {
        // Shards written up to 0.88.1 are plain JSON.
        guard data.starts(with: self.magic) else {
            return try decoder.decode([String: CostUsageClaudeCache.File].self, from: data)
        }
        let data = data.dropFirst(Self.magic.count)
        guard data.count >= 4 else { throw CocoaError(.fileReadCorruptFile) }
        let headerCount = data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
        guard data.count - 4 >= headerCount else { throw CocoaError(.fileReadCorruptFile) }
        let body = data.dropFirst(4)
        let records = try decoder.decode(Records.self, from: body.prefix(headerCount))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try body.dropFirst(headerCount).withUnsafeBytes { bytes in
            var reader = CostUsagePackedReader(bytes: bytes)
            func string(_ index: Int) throws -> String {
                guard records.strings.indices.contains(index) else { throw CocoaError(.fileReadCorruptFile) }
                return records.strings[index]
            }
            var values: [String: CostUsageClaudeCache.File] = .init(minimumCapacity: records.files.count)
            for path in records.files.keys.sorted() {
                guard let record = records.files[path] else { continue }
                var usage = record.usage
                if let count = record.rowCount {
                    // Every row takes several bytes, so a corrupt count cannot reserve more than the file holds.
                    guard count >= 0, count <= reader.remaining else { throw CocoaError(.fileReadCorruptFile) }
                    var rows: [CostUsageScanner.ClaudeUsageRow] = []
                    rows.reserveCapacity(count)
                    var timestamp: Int64 = 0
                    for _ in 0..<count {
                        let flags = try Flags(rawValue: reader.integer())
                        let day = try string(reader.integer())
                        let model = try string(reader.integer())
                        let session = try flags.contains(.session) ? string(reader.integer()) : nil
                        let message = try flags.contains(.message) ? reader.string() : nil
                        let request = try flags.contains(.request) ? reader.string() : nil
                        if flags.contains(.timestamp) { timestamp = try timestamp &+ Int64(reader.integer()) }
                        let input = try reader.integer()
                        let cacheRead = try reader.integer()
                        let cacheCreate = try reader.integer()
                        let output = try reader.integer()
                        let costNanos = try reader.integer()
                        try rows.append(CostUsageScanner.ClaudeUsageRow(
                            dayKey: day,
                            model: model,
                            sessionId: session,
                            messageId: message,
                            requestId: request,
                            timestampUnixMs: flags.contains(.timestamp) ? timestamp : nil,
                            isSidechain: flags.contains(.sidechain),
                            pathRole: flags.contains(.subagent) ? .subagent : .parent,
                            input: input,
                            cacheRead: cacheRead,
                            cacheCreate: cacheCreate,
                            cacheCreate1h: flags.contains(.cacheCreate1h) ? reader.integer() : nil,
                            output: output,
                            costNanos: costNanos,
                            costPriced: flags.contains(.hasPriced) ? flags.contains(.priced) : nil,
                            isIncomplete: flags.contains(.hasIncomplete) ? flags.contains(.incomplete) : nil,
                            cacheCreateUnknown: flags.contains(.cacheCreateUnknown) ? reader.integer() : nil,
                            isVertexAI: flags.contains(.hasVertex) ? flags.contains(.vertex) : nil))
                    }
                    usage?.claudeRows = rows
                }
                values[path] = try CostUsageClaudeCache.File(
                    usage: usage,
                    sourceID: record.sourceID,
                    sourceKey: record.sourceKey,
                    dayBounds: record.dayBounds,
                    projectPaths: record.projectPaths,
                    encoder: encoder)
            }
            guard reader.remaining == 0 else { throw CocoaError(.fileReadCorruptFile) }
            return values
        }
    }
}

/// Zigzag varints and length-prefixed UTF-8.
struct CostUsagePackedWriter {
    private(set) var bytes: [UInt8] = []

    mutating func append(_ value: Int) {
        var rest = UInt64(bitPattern: Int64(value) << 1 ^ Int64(value) >> 63)
        while rest >= 0x80 {
            self.bytes.append(UInt8(truncatingIfNeeded: rest) | 0x80)
            rest >>= 7
        }
        self.bytes.append(UInt8(rest))
    }

    mutating func append(_ value: String) {
        self.append(value.utf8.count)
        self.bytes.append(contentsOf: value.utf8)
    }
}

struct CostUsagePackedReader {
    private let bytes: UnsafeRawBufferPointer
    private var offset = 0

    init(bytes: UnsafeRawBufferPointer) {
        self.bytes = bytes
    }

    var remaining: Int {
        self.bytes.count - self.offset
    }

    mutating func integer() throws -> Int {
        var value: UInt64 = 0
        var shift: UInt64 = 0
        while true {
            guard self.offset < self.bytes.count, shift < 64 else { throw CocoaError(.fileReadCorruptFile) }
            let byte = self.bytes[self.offset]
            self.offset += 1
            value |= UInt64(byte & 0x7F) << shift
            if byte < 0x80 { break }
            shift += 7
        }
        return Int(Int64(bitPattern: value >> 1) ^ -Int64(bitPattern: value & 1))
    }

    mutating func string() throws -> String {
        try Self.string(self.stringBytes())
    }

    /// Creates a string only if it differs from `last`.
    mutating func string(repeating last: inout String, sharedIn pool: CostUsageRowStringPool) throws -> String {
        let bytes = try self.stringBytes()
        let isRepeated = last.utf8.withContiguousStorageIfAvailable {
            $0.count == bytes.count && (bytes.isEmpty || memcmp($0.baseAddress!, bytes.baseAddress!, bytes.count) == 0)
        }
        if isRepeated != true { last = try pool.intern(Self.string(bytes)) }
        return last
    }

    mutating func skipString() throws {
        _ = try self.stringBytes()
    }

    private mutating func stringBytes() throws -> UnsafeRawBufferPointer {
        let count = try self.integer()
        guard count >= 0, count <= self.remaining else { throw CocoaError(.fileReadCorruptFile) }
        defer { self.offset += count }
        // Foundation takes a much slower path for a slice.
        return UnsafeRawBufferPointer(rebasing: self.bytes[self.offset..<self.offset + count])
    }

    private static func string(_ bytes: UnsafeRawBufferPointer) throws -> String {
        guard let value = String(bytes: bytes, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
        return value
    }
}
