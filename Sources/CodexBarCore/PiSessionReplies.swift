import Foundation

struct PiSessionReply: Equatable {
    var providerRawValue: String
    var dayKey: String
    var modelName: String
    var usage: PiPackedUsage
}

/// A file's replies by entry ID, needed only when a session has several files or a file grows. They are most of the
/// cache, which is read at every refresh, so they stay packed until then.
struct PiSessionReplies: Codable, Equatable {
    /// Provider, day and model, which most replies of a file share.
    private var kinds: [[String]] = []
    private var bytes = Data()

    init(_ replies: [String: PiSessionReply]) {
        var indexes: [[String]: Int] = [:]
        for (entryID, reply) in replies.sorted(by: { $0.key < $1.key }) {
            let kind = [reply.providerRawValue, reply.dayKey, reply.modelName]
            let index = indexes[kind] ?? self.kinds.count
            if index == self.kinds.count {
                indexes[kind] = index
                self.kinds.append(kind)
            }
            let usage = reply.usage
            self.append(index)
            self.append(entryID.utf8.count)
            self.bytes.append(contentsOf: entryID.utf8)
            for value in [
                usage.inputTokens, usage.cacheReadTokens, usage.cacheWriteTokens, usage.outputTokens,
                usage.totalTokens, Int(usage.costNanos), usage.costSampleCount, usage.usageSampleCount ?? 0,
            ] {
                self.append(value)
            }
        }
    }

    /// Nil when the bytes are damaged.
    func byEntryID() -> [String: PiSessionReply]? {
        var replies: [String: PiSessionReply] = [:]
        var rest = self.bytes[...]
        while !rest.isEmpty {
            guard let index = Self.integer(&rest), self.kinds.indices.contains(index), self.kinds[index].count == 3,
                  let length = Self.integer(&rest), length >= 0, length <= rest.count
            else { return nil }
            let entryID = String(bytes: rest.prefix(length), encoding: .utf8)
            rest = rest.dropFirst(length)
            var values: [Int] = []
            while values.count < 8, let value = Self.integer(&rest) {
                values.append(value)
            }
            guard let entryID, values.count == 8 else { return nil }
            let kind = self.kinds[index]
            replies[entryID] = PiSessionReply(
                providerRawValue: kind[0],
                dayKey: kind[1],
                modelName: kind[2],
                usage: PiPackedUsage(
                    inputTokens: values[0],
                    cacheReadTokens: values[1],
                    cacheWriteTokens: values[2],
                    outputTokens: values[3],
                    totalTokens: values[4],
                    costNanos: Int64(values[5]),
                    costSampleCount: values[6],
                    usageSampleCount: values[7]))
        }
        return replies
    }

    /// Seven bits per byte, the lowest first; the top bit announces another byte.
    private mutating func append(_ value: Int) {
        var value = UInt(bitPattern: value)
        while value > 0x7F {
            self.bytes.append(UInt8(truncatingIfNeeded: value) | 0x80)
            value >>= 7
        }
        self.bytes.append(UInt8(value))
    }

    private static func integer(_ bytes: inout Data.SubSequence) -> Int? {
        var value: UInt = 0
        for shift in stride(from: 0, to: UInt.bitWidth, by: 7) {
            guard let byte = bytes.popFirst() else { return nil }
            value |= UInt(byte & 0x7F) << UInt(shift)
            if byte < 0x80 { return Int(bitPattern: value) }
        }
        return nil
    }
}
