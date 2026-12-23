import Foundation

/// Remembers one answer per model name. Reports ask for every request, and neighboring requests nearly always use the
/// same model, so the last answer comes first.
struct CostUsageModelMemo<Value> {
    /// Transcripts control these names, so neither their number nor their length may grow the memo without bound.
    static var entryLimit: Int {
        1024
    }

    static var keyByteLimit: Int {
        512
    }

    private var last: (model: String, value: Value)?
    /// Swift String equality folds canonically equivalent spellings; keep serialized model bytes exact.
    private var values: [[UInt8]: Value] = [:]

    #if DEBUG
    var keyByteCount: Int {
        self.values.keys.reduce(0) { $0 + $1.count }
    }
    #endif

    mutating func value(for model: String, resolve: (String) -> Value) -> Value {
        if let last = self.last, last.model.hasSameBytes(as: model) { return last.value }
        guard model.utf8.count <= Self.keyByteLimit else { return resolve(model) }
        let key = Array(model.utf8)
        let value = self.values[key] ?? resolve(model)
        if self.values.count < Self.entryLimit { self.values[key] = value }
        self.last = (model, value)
        return value
    }
}

extension String {
    /// `==` also accepts canonically equivalent spellings, and comparing `utf8` element by element is slow.
    func hasSameBytes(as other: String) -> Bool {
        let same = self.utf8.withContiguousStorageIfAvailable { bytes in
            other.utf8.withContiguousStorageIfAvailable { otherBytes in
                guard bytes.count == otherBytes.count else { return false }
                guard let start = bytes.baseAddress, let otherStart = otherBytes.baseAddress else { return true }
                return memcmp(start, otherStart, bytes.count) == 0
            }
        }
        return same.flatMap(\.self) ?? self.utf8.elementsEqual(other.utf8)
    }
}
