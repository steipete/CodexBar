import Foundation

/// A long history holds hundreds of thousands of rows and is read back as a whole, so the ledger stores each row as a
/// small binary record. Earlier versions wrote JSON, which stays readable until the session is saved again.
extension CostUsageScanner.CodexUsageRow {
    private static let packedFormat: UInt8 = 1

    private struct Fields: OptionSet {
        let rawValue: Int
        static let rawModel = Self(rawValue: 1 << 0)
        static let turnID = Self(rawValue: 1 << 1)
        static let eventIndex = Self(rawValue: 1 << 2)
        static let timestamp = Self(rawValue: 1 << 3)
        static let reasoning = Self(rawValue: 1 << 4)
        static let responseID = Self(rawValue: 1 << 5)
        static let mirrorKeys = Self(rawValue: 1 << 6)
        static let knownCost = Self(rawValue: 1 << 7)
        static let unpricedTokens = Self(rawValue: 1 << 8)
        static let pricingModel = Self(rawValue: 1 << 9)
        static let pricingMode = Self(rawValue: 1 << 10)
    }

    /// Nearly every row repeats the names of the one before it.
    struct Strings {
        /// Only a scan compares requests by their mirror keys.
        let includesMirrorKeys: Bool
        fileprivate let pool = CostUsageRowStringPool()
        fileprivate var day = ""
        fileprivate var model = ""
        fileprivate var rawModel = ""
        fileprivate var turnID = ""
        fileprivate var pricingModel = ""
        fileprivate var pricingMode = ""

        init(includesMirrorKeys: Bool = true) {
            self.includesMirrorKeys = includesMirrorKeys
        }
    }

    static func isPacked(_ payload: UnsafeRawBufferPointer) -> Bool {
        payload.first == self.packedFormat
    }

    static func hasPackedEventIndex(_ header: UnsafeRawBufferPointer) -> Bool {
        var reader = CostUsagePackedReader(bytes: UnsafeRawBufferPointer(rebasing: header.dropFirst()))
        guard let flags = try? reader.integer() else { return false }
        return Fields(rawValue: flags).contains(.eventIndex)
    }

    /// Leaves out `isIncludedInPlan`, which only report copies carry.
    var packedPayload: Data {
        var fields: Fields = []
        var writer = CostUsagePackedWriter()
        func add(_ field: Fields, _ value: String?) {
            guard let value else { return }
            fields.insert(field)
            writer.append(value)
        }
        func add(_ field: Fields, _ value: Int?) {
            guard let value else { return }
            fields.insert(field)
            writer.append(value)
        }
        writer.append(self.day)
        writer.append(self.model)
        writer.append(self.input)
        writer.append(self.cached)
        writer.append(self.output)
        add(.rawModel, self.rawModel)
        add(.turnID, self.turnID)
        add(.eventIndex, self.eventIndex)
        add(.timestamp, self.timestampUnixMs.map(Int.init))
        add(.reasoning, self.reasoning)
        add(.responseID, self.responseID.map(CostUsageIdentity.compact))
        if let keys = self.requestMirrorKeys {
            add(.mirrorKeys, keys.count)
            keys.forEach { writer.append(CostUsageIdentity.compact($0)) }
        }
        add(.knownCost, self.knownCostNanos.map(Int.init))
        add(.unpricedTokens, self.unpricedTokens)
        add(.pricingModel, self.pricingModel)
        add(.pricingMode, self.pricingMode)
        var header = CostUsagePackedWriter()
        header.append(fields.rawValue)
        return Data([Self.packedFormat] + header.bytes + writer.bytes)
    }

    init(payload: UnsafeRawBufferPointer, decoder: JSONDecoder, strings: inout Strings) throws {
        if Self.isPacked(payload) {
            try self.init(packed: UnsafeRawBufferPointer(rebasing: payload.dropFirst()), strings: &strings)
            return
        }
        self = try decoder.decode(Self.self, from: Data(payload))
        self.turnID = self.turnID.map(strings.pool.intern)
        self.responseID = self.responseID.map(CostUsageIdentity.compact)
        self.requestMirrorKeys = self.requestMirrorKeys?.map(CostUsageIdentity.compact)
    }

    private init(packed bytes: UnsafeRawBufferPointer, strings: inout Strings) throws {
        var reader = CostUsagePackedReader(bytes: bytes)
        let fields = try Fields(rawValue: reader.integer())
        func string(_ field: Fields, repeating last: inout String) throws -> String? {
            try fields.contains(field) ? reader.string(repeating: &last, sharedIn: strings.pool) : nil
        }
        func integer(_ field: Fields) throws -> Int? {
            try fields.contains(field) ? reader.integer() : nil
        }
        self.day = try reader.string(repeating: &strings.day, sharedIn: strings.pool)
        self.model = try reader.string(repeating: &strings.model, sharedIn: strings.pool)
        self.input = try reader.integer()
        self.cached = try reader.integer()
        self.output = try reader.integer()
        self.rawModel = try string(.rawModel, repeating: &strings.rawModel)
        self.turnID = try string(.turnID, repeating: &strings.turnID)
        self.eventIndex = try integer(.eventIndex)
        self.timestampUnixMs = try integer(.timestamp).map(Int64.init)
        self.reasoning = try integer(.reasoning)
        self.responseID = try fields.contains(.responseID) ? reader.string() : nil
        if let count = try integer(.mirrorKeys) {
            // A corrupt count cannot ask for more keys than the record has bytes.
            guard count >= 0, count <= reader.remaining else { throw CocoaError(.fileReadCorruptFile) }
            if strings.includesMirrorKeys {
                self.requestMirrorKeys = try (0..<count).map { _ in try reader.string() }
            } else {
                for _ in 0..<count {
                    try reader.skipString()
                }
            }
        }
        self.knownCostNanos = try integer(.knownCost).map(Int64.init)
        self.unpricedTokens = try integer(.unpricedTokens)
        self.pricingModel = try string(.pricingModel, repeating: &strings.pricingModel)
        self.pricingMode = try string(.pricingMode, repeating: &strings.pricingMode)
        guard reader.remaining == 0 else { throw CocoaError(.fileReadCorruptFile) }
    }
}
