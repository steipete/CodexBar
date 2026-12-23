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
        let count = model.utf8.count
        if let last = self.last, last.model.utf8.count == count, last.model.utf8.elementsEqual(model.utf8) {
            return last.value
        }
        guard count <= Self.keyByteLimit else { return resolve(model) }
        let key = Array(model.utf8)
        let value = self.values[key] ?? resolve(model)
        if self.values.count < Self.entryLimit { self.values[key] = value }
        self.last = (model, value)
        return value
    }
}
