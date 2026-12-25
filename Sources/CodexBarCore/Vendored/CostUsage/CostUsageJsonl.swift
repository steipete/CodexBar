import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

enum CostUsageJsonl {
    struct Line {
        let bytes: Data
        let wasTruncated: Bool
        let startOffset: Int64
        let endOffset: Int64

        init(
            bytes: Data,
            wasTruncated: Bool,
            startOffset: Int64 = 0,
            endOffset: Int64 = 0)
        {
            self.bytes = bytes
            self.wasTruncated = wasTruncated
            self.startOffset = startOffset
            self.endOffset = endOffset
        }
    }

    struct ResumeState: Codable, Equatable {
        let offset: Int64
        fileprivate let lineStartOffset: Int64
        fileprivate let prefix: Data
        fileprivate let lineBytes: Int
        fileprivate let truncated: Bool
        fileprivate let jsonTailState: JSONTailState
    }

    struct ScanProgress {
        let committedOffset: Int64
        let readOffset: Int64
        let resumeState: ResumeState?
    }

    fileprivate struct JSONTailState: Codable, Equatable {
        private enum ScalarState: Codable, Equatable {
            case notScalar
            case trueLiteral(Int)
            case falseLiteral(Int)
            case nullLiteral(Int)
            case number(NumberState)
            case invalid
        }

        private enum NumberState: Codable, Equatable {
            private enum ByteKind {
                case zero
                case digit
                case decimalPoint
                case exponentMarker
                case sign
                case whitespace
                case other

                init(_ byte: UInt8) {
                    switch byte {
                    case 0x30: self = .zero
                    case 0x31...0x39: self = .digit
                    case 0x2E: self = .decimalPoint
                    case 0x65, 0x45: self = .exponentMarker
                    case 0x2B, 0x2D: self = .sign
                    case 0x20, 0x09, 0x0A, 0x0D: self = .whitespace
                    default: self = .other
                    }
                }
            }

            case sign
            case zero
            case integer
            case decimalPoint
            case fraction
            case exponentMarker
            case exponentSign
            case exponentDigits
            case finished
            case invalid

            var canCommitAtEOF: Bool {
                switch self {
                case .finished, .invalid:
                    true
                case .sign, .zero, .integer, .decimalPoint, .fraction,
                     .exponentMarker, .exponentSign, .exponentDigits:
                    false
                }
            }

            func appending(_ byte: UInt8) -> Self {
                switch (self, ByteKind(byte)) {
                case (.invalid, _): .invalid
                case (.finished, .whitespace): .finished
                case (.sign, .zero): .zero
                case (.sign, .digit): .integer
                case (.zero, .decimalPoint): .decimalPoint
                case (.zero, .exponentMarker): .exponentMarker
                case (.integer, .zero), (.integer, .digit): .integer
                case (.integer, .decimalPoint): .decimalPoint
                case (.integer, .exponentMarker): .exponentMarker
                case (.decimalPoint, .zero), (.decimalPoint, .digit): .fraction
                case (.fraction, .zero), (.fraction, .digit): .fraction
                case (.fraction, .exponentMarker): .exponentMarker
                case (.exponentMarker, .sign): .exponentSign
                case (.exponentMarker, .zero), (.exponentMarker, .digit): .exponentDigits
                case (.exponentSign, .zero), (.exponentSign, .digit): .exponentDigits
                case (.exponentDigits, .zero), (.exponentDigits, .digit): .exponentDigits
                case (.zero, .whitespace),
                     (.integer, .whitespace),
                     (.fraction, .whitespace),
                     (.exponentDigits, .whitespace): .finished
                default: .invalid
                }
            }
        }

        private static let trueLiteral = Array("true".utf8)
        private static let falseLiteral = Array("false".utf8)
        private static let nullLiteral = Array("null".utf8)

        private var containerDepth = 0
        private var insideString = false
        private var escaping = false
        private var sawNonWhitespace = false
        private var scalarState = ScalarState.notScalar

        /// Persisted Codable checkpoints can contain unusual counters. Preserve the scalar updater
        /// when skipping could bypass checked depth arithmetic or literal indexing.
        func canSkipTerminatedSpanUpdates(count: Int) -> Bool {
            guard self.containerDepth >= 0, self.containerDepth <= Int.max - count else { return false }
            switch self.scalarState {
            case let .trueLiteral(matched), let .falseLiteral(matched), let .nullLiteral(matched):
                return matched >= 0
            case .notScalar, .number, .invalid:
                return true
            }
        }

        mutating func reset() {
            self = Self()
        }

        var isStructurallyComplete: Bool {
            guard self.sawNonWhitespace else { return false }
            switch self.scalarState {
            case .notScalar:
                return !self.insideString && self.containerDepth == 0
            case let .trueLiteral(matched):
                return matched == Self.trueLiteral.count
            case let .falseLiteral(matched):
                return matched == Self.falseLiteral.count
            case let .nullLiteral(matched):
                return matched == Self.nullLiteral.count
            case let .number(state):
                return state.canCommitAtEOF
            case .invalid:
                return true
            }
        }

        /// Equivalent to calling `append(_:)` for each byte. A record that spans read chunks can be
        /// megabytes of string payload (tool output, base64 images); while inside a string only `"`
        /// and `\` change state, so jump between them with `memchr` instead of stepping every byte.
        mutating func append(contentsOf base: UnsafePointer<UInt8>, count: Int) {
            var index = 0
            // Cached position of the next `"` at or after `index`; `count` when there is none.
            var nextQuote = -1
            while index < count {
                guard self.sawNonWhitespace, case .notScalar = self.scalarState else {
                    self.append(base[index])
                    index += 1
                    continue
                }
                guard self.insideString else {
                    self.appendContainer(base[index])
                    index += 1
                    continue
                }
                if self.escaping {
                    self.escaping = false
                    index += 1
                    continue
                }
                if nextQuote < index {
                    nextQuote = Self.firstIndex(of: 0x22, in: base, from: index, to: count) ?? count
                }
                if let backslash = Self.firstIndex(of: 0x5C, in: base, from: index, to: nextQuote) {
                    self.escaping = true
                    index = backslash + 1
                    continue
                }
                guard nextQuote < count else { return }
                self.insideString = false
                index = nextQuote + 1
            }
        }

        private static func firstIndex(
            of byte: UInt8,
            in base: UnsafePointer<UInt8>,
            from start: Int,
            to end: Int) -> Int?
        {
            guard start < end else { return nil }
            #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
            guard let match = memchr(base.advanced(by: start), Int32(byte), end - start) else { return nil }
            return base.distance(to: match.assumingMemoryBound(to: UInt8.self))
            #else
            var index = start
            while index < end {
                if base[index] == byte { return index }
                index += 1
            }
            return nil
            #endif
        }

        mutating func append(_ byte: UInt8) {
            if !self.sawNonWhitespace {
                self.start(byte)
                return
            }

            guard !self.appendScalar(byte) else { return }
            self.appendContainer(byte)
        }

        private mutating func start(_ byte: UInt8) {
            guard !Self.isWhitespace(byte) else { return }
            self.sawNonWhitespace = true
            switch byte {
            case 0x22:
                self.insideString = true
            case 0x7B, 0x5B:
                self.containerDepth = 1
            case 0x74:
                self.scalarState = .trueLiteral(1)
            case 0x66:
                self.scalarState = .falseLiteral(1)
            case 0x6E:
                self.scalarState = .nullLiteral(1)
            case 0x2D:
                self.scalarState = .number(.sign)
            case 0x30:
                self.scalarState = .number(.zero)
            case 0x31...0x39:
                self.scalarState = .number(.integer)
            default:
                self.scalarState = .invalid
            }
        }

        private mutating func appendScalar(_ byte: UInt8) -> Bool {
            switch self.scalarState {
            case let .trueLiteral(matched):
                self.scalarState = self.advanceLiteral(byte, expected: Self.trueLiteral, matched: matched)
                    .map(ScalarState.trueLiteral) ?? .invalid
                return true
            case let .falseLiteral(matched):
                self.scalarState = self.advanceLiteral(byte, expected: Self.falseLiteral, matched: matched)
                    .map(ScalarState.falseLiteral) ?? .invalid
                return true
            case let .nullLiteral(matched):
                self.scalarState = self.advanceLiteral(byte, expected: Self.nullLiteral, matched: matched)
                    .map(ScalarState.nullLiteral) ?? .invalid
                return true
            case let .number(state):
                self.scalarState = .number(state.appending(byte))
                return true
            case .invalid:
                return true
            case .notScalar:
                return false
            }
        }

        private mutating func appendContainer(_ byte: UInt8) {
            if self.insideString {
                if self.escaping {
                    self.escaping = false
                } else if byte == 0x5C {
                    self.escaping = true
                } else if byte == 0x22 {
                    self.insideString = false
                }
                return
            }

            switch byte {
            case 0x20, 0x09, 0x0D:
                return
            case 0x22:
                self.insideString = true
            case 0x7B, 0x5B:
                self.containerDepth += 1
            case 0x7D, 0x5D:
                self.containerDepth = max(0, self.containerDepth - 1)
            default:
                break
            }
        }

        private func advanceLiteral(
            _ byte: UInt8,
            expected: [UInt8],
            matched: Int) -> Int?
        {
            if matched < expected.count {
                return byte == expected[matched] ? matched + 1 : nil
            }
            return Self.isWhitespace(byte) ? matched : nil
        }

        private static func isWhitespace(_ byte: UInt8) -> Bool {
            byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
        }
    }

    #if DEBUG
    /// Feeds `bytes` to one tail state byte by byte and to another in bulk spans cut at `splits`,
    /// then reports whether both reached the same state.
    static func bulkTailStateMatchesBytewiseForTesting(_ bytes: [UInt8], splits: [Int]) -> Bool {
        var bytewise = JSONTailState()
        for byte in bytes {
            bytewise.append(byte)
        }
        var bulk = JSONTailState()
        bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            var start = 0
            for cut in (splits.filter { $0 > 0 && $0 < bytes.count }.sorted() + [bytes.count]) where cut > start {
                bulk.append(contentsOf: base.advanced(by: start), count: cut - start)
                start = cut
            }
        }
        return bytewise == bulk
    }
    #endif

    @discardableResult
    static func scan(
        fileURL: URL,
        offset: Int64 = 0,
        maxLineBytes: Int,
        prefixBytes: Int,
        onLine: (Line) -> Void) throws
        -> Int64
    {
        try self.scan(
            fileURL: fileURL,
            offset: offset,
            maxLineBytes: maxLineBytes,
            prefixBytes: prefixBytes,
            maxBytesToRead: nil,
            checkCancellation: nil,
            onLine: onLine)
    }

    @discardableResult
    static func scan(
        fileURL: URL,
        offset: Int64 = 0,
        maxLineBytes: Int,
        prefixBytes: Int,
        maxBytesToRead: Int64? = nil,
        checkCancellation: (() throws -> Void)? = nil,
        onLine: (Line) -> Void) throws
        -> Int64
    {
        try self.scanBounded(
            fileURL: fileURL,
            offset: offset,
            maxLineBytes: maxLineBytes,
            prefixBytes: prefixBytes,
            maxBytesToRead: maxBytesToRead,
            resumeState: nil,
            shouldStop: nil,
            checkCancellation: checkCancellation,
            onLine: onLine).committedOffset
    }

    // swiftlint:disable:next function_parameter_count
    static func scanBounded(
        fileURL: URL,
        offset: Int64 = 0,
        maxLineBytes: Int,
        prefixBytes: Int,
        maxBytesToRead: Int64?,
        resumeState: ResumeState?,
        archive: CodexArchiveReader? = nil,
        shouldStop: ((Int64) -> Bool)? = nil,
        checkCancellation: (() throws -> Void)? = nil,
        onLine: (Line) -> Void) throws -> ScanProgress
    {
        let handle = try archive == nil ? FileHandle(forReadingFrom: fileURL) : nil
        defer { try? handle?.close() }

        let startOffset = resumeState?.offset ?? max(0, offset)
        if startOffset > 0 {
            try handle?.seek(toOffset: UInt64(startOffset))
        }

        var current = resumeState?.prefix ?? Data()
        current.reserveCapacity(4 * 1024)
        var lineBytes = resumeState?.lineBytes ?? 0
        var truncated = resumeState?.truncated ?? false
        var bytesRead: Int64 = 0
        var lineStartOffset = resumeState?.lineStartOffset ?? startOffset
        var committedOffset = lineStartOffset
        var jsonTailState = resumeState?.jsonTailState ?? JSONTailState()
        let fileSize = archive == nil
            ? (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?.int64Value
            : nil

        func appendSegment(_ bytes: UnsafePointer<UInt8>, count: Int) {
            guard count > 0 else { return }
            lineBytes += count
            if current.count < prefixBytes {
                let appendCount = min(prefixBytes - current.count, count)
                if appendCount > 0 {
                    current.append(bytes, count: appendCount)
                }
            }
            if lineBytes > maxLineBytes || lineBytes > prefixBytes {
                truncated = true
            }
        }

        func flushLine(endOffset: Int64) {
            guard lineBytes > 0 else { return }
            let line = Line(
                bytes: current,
                wasTruncated: truncated,
                startOffset: lineStartOffset,
                endOffset: endOffset)
            onLine(line)
            current.removeAll(keepingCapacity: true)
            lineBytes = 0
            truncated = false
            jsonTailState.reset()
        }

        func currentResumeState() -> ResumeState? {
            guard lineBytes > 0 else { return nil }
            return ResumeState(
                offset: startOffset + bytesRead,
                lineStartOffset: lineStartOffset,
                prefix: current,
                lineBytes: lineBytes,
                truncated: truncated,
                jsonTailState: jsonTailState)
        }

        func hasCompleteJSONTail() -> Bool {
            guard jsonTailState.isStructurallyComplete else { return false }
            if truncated {
                // The full record is intentionally not retained. Its incremental state is enough
                // to keep incomplete containers, strings, literals, and numbers retriable.
                return true
            }
            guard lineBytes == current.count else { return false }
            return (try? JSONSerialization.jsonObject(with: current, options: [.fragmentsAllowed])) != nil
        }

        while true {
            try checkCancellation?()
            if bytesRead > 0, shouldStop?(bytesRead) == true {
                break
            }
            let remaining = maxBytesToRead.map { max(0, $0 - bytesRead) }
            if remaining == 0 {
                if let fileSize, startOffset + bytesRead >= fileSize, hasCompleteJSONTail() {
                    flushLine(endOffset: startOffset + bytesRead)
                    committedOffset = startOffset + bytesRead
                    lineStartOffset = committedOffset
                }
                break
            }
            let reachedEOF = try autoreleasepool {
                let readCount = min(256 * 1024, Int(remaining ?? Int64(256 * 1024)))
                let chunk = try archive?.read(readCount) ?? handle?.read(upToCount: readCount) ?? Data()
                if chunk.isEmpty {
                    if hasCompleteJSONTail() {
                        flushLine(endOffset: startOffset + bytesRead)
                        committedOffset = startOffset + bytesRead
                        lineStartOffset = committedOffset
                    }
                    return true
                }

                try checkCancellation?()
                bytesRead += Int64(chunk.count)
                let chunkStartOffset = startOffset + bytesRead - Int64(chunk.count)
                chunk.withUnsafeBytes { rawBuffer in
                    guard let base = rawBuffer.bindMemory(to: UInt8.self).baseAddress else { return }
                    var segmentStart = 0
                    while segmentStart < rawBuffer.count {
                        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
                        guard let newline = memchr(
                            base.advanced(by: segmentStart),
                            0x0A,
                            rawBuffer.count - segmentStart) else { break }
                        let index = base.distance(to: newline.assumingMemoryBound(to: UInt8.self))
                        #else
                        var index = segmentStart
                        while index < rawBuffer.count, base[index] != 0x0A {
                            index += 1
                        }
                        guard index < rawBuffer.count else { break }
                        #endif
                        // A negative decoded line count can keep tail state alive across the flush.
                        if lineBytes < 0 || !jsonTailState.canSkipTerminatedSpanUpdates(count: index - segmentStart) {
                            jsonTailState.append(
                                contentsOf: base.advanced(by: segmentStart),
                                count: index - segmentStart)
                        }
                        appendSegment(base.advanced(by: segmentStart), count: index - segmentStart)
                        let lineEndOffset = chunkStartOffset + Int64(index + 1)
                        flushLine(endOffset: lineEndOffset)
                        committedOffset = lineEndOffset
                        lineStartOffset = committedOffset
                        segmentStart = index + 1
                    }
                    if segmentStart < rawBuffer.count {
                        jsonTailState.append(
                            contentsOf: base.advanced(by: segmentStart),
                            count: rawBuffer.count - segmentStart)
                        appendSegment(base.advanced(by: segmentStart), count: rawBuffer.count - segmentStart)
                    }
                }
                return false
            }
            if reachedEOF {
                break
            }
            try checkCancellation?()
        }

        return ScanProgress(
            committedOffset: committedOffset,
            readOffset: startOffset + bytesRead,
            resumeState: currentResumeState())
    }
}
