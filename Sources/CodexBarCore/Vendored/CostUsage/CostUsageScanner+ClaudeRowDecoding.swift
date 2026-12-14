import Foundation

/// One cache decode or transcript scan owns each pool.
final class CostUsageRowStringPool: @unchecked Sendable {
    static let key = CodingUserInfoKey(rawValue: "costUsageRowStringPool")!
    private let lock = NSLock()
    private var strings: [Data: String] = [:]

    func intern(_ value: String) -> String {
        // Small strings store their bytes inline; pooling them only grows the temporary index.
        guard value.utf8.count > 15 else { return value }
        return self.lock.withLock {
            // String equality folds NFC/NFD spellings; artifact bytes must remain exact.
            let key = Data(value.utf8)
            if let existing = self.strings[key] { return existing }
            var shared = value
            shared.makeContiguousUTF8()
            self.strings[key] = shared
            return shared
        }
    }
}

extension CostUsageScanner {
    struct ClaudeUsageRow: Codable, Equatable, Sendable {
        private struct Counts: Equatable {
            let input: Int
            let read: Int
            let create: Int
            let oneHour: Int?
            let unknown: Int?
            let output: Int
        }

        /// Keep ordinary token counts inline. Oversized transcripts and old caches retain the full Int range.
        private enum Tokens: Equatable {
            case compact(Int32, Int32, Int32, Int32, Int32?, Int32?)
            indirect case wide(Counts)

            init(_ counts: Counts) {
                if let input = Int32(exactly: counts.input), let output = Int32(exactly: counts.output),
                   let read = Int32(exactly: counts.read), let create = Int32(exactly: counts.create),
                   let hour = Int32(exactly: counts.oneHour ?? 0), let unknown = Int32(exactly: counts.unknown ?? 0)
                {
                    self = .compact(
                        input,
                        output,
                        read,
                        create,
                        counts.oneHour == nil ? nil : hour,
                        counts.unknown == nil ? nil : unknown)
                } else {
                    self = .wide(counts)
                }
            }

            var values: Counts {
                switch self {
                case let .compact(input, output, read, create, oneHour, unknown):
                    Counts(
                        input: Int(input),
                        read: Int(read),
                        create: Int(create),
                        oneHour: oneHour.map(Int.init),
                        unknown: unknown.map(Int.init),
                        output: Int(output))
                case let .wide(counts):
                    counts
                }
            }
        }

        let dayKey: String
        let model: String
        let sessionId: String?
        let messageId: String?
        let requestId: String?
        let timestampUnixMs: Int64?
        let isSidechain: Bool
        let pathRole: ClaudePathRole
        let costPriced: Bool?
        let isIncomplete: Bool?
        let isVertexAI: Bool?
        let costNanos: Int
        private let tokens: Tokens

        var input: Int {
            self.tokens.values.input
        }

        var output: Int {
            self.tokens.values.output
        }

        var cacheRead: Int {
            self.tokens.values.read
        }

        var cacheCreate: Int {
            self.tokens.values.create
        }

        var cacheCreate1h: Int? {
            self.tokens.values.oneHour
        }

        var cacheCreateUnknown: Int? {
            self.tokens.values.unknown
        }

        init(
            dayKey: String,
            model: String,
            sessionId: String?,
            messageId: String?,
            requestId: String?,
            timestampUnixMs: Int64?,
            isSidechain: Bool,
            pathRole: ClaudePathRole,
            input: Int,
            cacheRead: Int,
            cacheCreate: Int,
            cacheCreate1h: Int?,
            output: Int,
            costNanos: Int,
            costPriced: Bool?,
            isIncomplete: Bool? = nil,
            cacheCreateUnknown: Int? = nil,
            isVertexAI: Bool? = nil)
        {
            self.dayKey = dayKey
            self.model = model
            self.sessionId = sessionId
            self.messageId = messageId
            self.requestId = requestId
            self.timestampUnixMs = timestampUnixMs
            self.isSidechain = isSidechain
            self.pathRole = pathRole
            self.tokens = Tokens(Counts(
                input: input,
                read: cacheRead,
                create: cacheCreate,
                oneHour: cacheCreate1h,
                unknown: cacheCreateUnknown,
                output: output))
            self.costNanos = costNanos
            self.costPriced = costPriced
            self.isIncomplete = isIncomplete
            self.isVertexAI = isVertexAI
        }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            let pool = decoder.userInfo[CostUsageRowStringPool.key] as? CostUsageRowStringPool
            self.dayKey = try values.decode(String.self, forKey: .dayKey)
            let model = try values.decode(String.self, forKey: .model)
            self.model = pool?.intern(model) ?? model
            self.sessionId = try values.decodeIfPresent(String.self, forKey: .sessionId).map { pool?.intern($0) ?? $0 }
            self.messageId = try values.decodeIfPresent(String.self, forKey: .messageId)
            self.requestId = try values.decodeIfPresent(String.self, forKey: .requestId)
            self.timestampUnixMs = try values.decodeIfPresent(Int64.self, forKey: .timestampUnixMs)
            self.isSidechain = try values.decode(Bool.self, forKey: .isSidechain)
            self.pathRole = try values.decode(CostUsageScanner.ClaudePathRole.self, forKey: .pathRole)
            self.tokens = try Tokens(Counts(
                input: values.decode(Int.self, forKey: .input),
                read: values.decode(Int.self, forKey: .cacheRead),
                create: values.decode(Int.self, forKey: .cacheCreate),
                oneHour: values.decodeIfPresent(Int.self, forKey: .cacheCreate1h),
                unknown: values.decodeIfPresent(Int.self, forKey: .cacheCreateUnknown),
                output: values.decode(Int.self, forKey: .output)))
            self.costNanos = try values.decode(Int.self, forKey: .costNanos)
            self.costPriced = try values.decodeIfPresent(Bool.self, forKey: .costPriced)
            self.isIncomplete = try values.decodeIfPresent(Bool.self, forKey: .isIncomplete)
            self.isVertexAI = try values.decodeIfPresent(Bool.self, forKey: .isVertexAI)
        }

        func encode(to encoder: any Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(self.dayKey, forKey: .dayKey)
            try values.encode(self.model, forKey: .model)
            try values.encodeIfPresent(self.sessionId, forKey: .sessionId)
            try values.encodeIfPresent(self.messageId, forKey: .messageId)
            try values.encodeIfPresent(self.requestId, forKey: .requestId)
            try values.encodeIfPresent(self.timestampUnixMs, forKey: .timestampUnixMs)
            try values.encode(self.isSidechain, forKey: .isSidechain)
            try values.encode(self.pathRole, forKey: .pathRole)
            try values.encode(self.input, forKey: .input)
            try values.encode(self.cacheRead, forKey: .cacheRead)
            try values.encode(self.cacheCreate, forKey: .cacheCreate)
            try values.encodeIfPresent(self.cacheCreate1h, forKey: .cacheCreate1h)
            try values.encodeIfPresent(self.cacheCreateUnknown, forKey: .cacheCreateUnknown)
            try values.encode(self.output, forKey: .output)
            try values.encode(self.costNanos, forKey: .costNanos)
            try values.encodeIfPresent(self.costPriced, forKey: .costPriced)
            try values.encodeIfPresent(self.isIncomplete, forKey: .isIncomplete)
            try values.encodeIfPresent(self.isVertexAI, forKey: .isVertexAI)
        }
    }
}

extension KeyedDecodingContainer {
    /// Synthesis selects this overload for retained Claude rows; keep optional-key semantics unchanged.
    func decodeIfPresent(
        _ type: [CostUsageScanner.ClaudeUsageRow].Type,
        forKey key: Key) throws -> [CostUsageScanner.ClaudeUsageRow]?
    {
        guard self.contains(key), try !self.decodeNil(forKey: key) else { return nil }
        var values = try self.nestedUnkeyedContainer(forKey: key)
        var rows: [CostUsageScanner.ClaudeUsageRow] = []
        rows.reserveCapacity(values.count ?? 0)
        while !values.isAtEnd {
            try rows.append(values.decode(CostUsageScanner.ClaudeUsageRow.self))
        }
        return rows
    }
}
