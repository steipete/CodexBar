import Foundation

/// One cache decode or transcript scan owns each pool.
final class CostUsageRowStringPool: @unchecked Sendable {
    static let key = CodingUserInfoKey(rawValue: "costUsageRowStringPool")!
    private let lock = NSLock()
    private var strings: [Data: String] = [:]
    /// Neighboring rows usually belong to the same turn.
    private var last = ""

    func intern(_ value: String) -> String {
        // Small strings store their bytes inline; pooling them only grows the temporary index.
        guard value.utf8.count > 15 else { return value }
        return self.lock.withLock {
            // String equality folds NFC/NFD spellings; artifact bytes must remain exact.
            if self.last.utf8.count == value.utf8.count, self.last.utf8.elementsEqual(value.utf8) { return self.last }
            let key = Data(value.utf8)
            if let existing = self.strings[key] {
                self.last = existing
                return existing
            }
            var shared = value
            shared.makeContiguousUTF8()
            self.strings[key] = shared
            self.last = shared
            return shared
        }
    }
}

extension CostUsageScanner.ClaudeUsageRow {
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let pool = decoder.userInfo[CostUsageRowStringPool.key] as? CostUsageRowStringPool
        self.dayKey = try values.decode(String.self, forKey: .dayKey)
        let model = try values.decode(String.self, forKey: .model)
        self.model = pool?.intern(model) ?? model
        self.sessionId = try values.decodeIfPresent(String.self, forKey: .sessionId).map { pool?.intern($0) ?? $0 }
        self.messageId = try values.decodeIfPresent(String.self, forKey: .messageId)
            .map(CostUsageScanner.compactClaudeIdentifier)
        self.requestId = try values.decodeIfPresent(String.self, forKey: .requestId)
            .map(CostUsageScanner.compactClaudeIdentifier)
        self.timestampUnixMs = try values.decodeIfPresent(Int64.self, forKey: .timestampUnixMs)
        self.isSidechain = try values.decode(Bool.self, forKey: .isSidechain)
        self.pathRole = try values.decode(CostUsageScanner.ClaudePathRole.self, forKey: .pathRole)
        self.input = try values.decode(Int.self, forKey: .input)
        self.cacheRead = try values.decode(Int.self, forKey: .cacheRead)
        self.cacheCreate = try values.decode(Int.self, forKey: .cacheCreate)
        self.cacheCreate1h = try values.decodeIfPresent(Int.self, forKey: .cacheCreate1h)
        self.cacheCreateUnknown = try values.decodeIfPresent(Int.self, forKey: .cacheCreateUnknown)
        self.output = try values.decode(Int.self, forKey: .output)
        self.costNanos = try values.decode(Int.self, forKey: .costNanos)
        self.costPriced = try values.decodeIfPresent(Bool.self, forKey: .costPriced)
        self.isIncomplete = try values.decodeIfPresent(Bool.self, forKey: .isIncomplete)
        self.isVertexAI = try values.decodeIfPresent(Bool.self, forKey: .isVertexAI)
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
