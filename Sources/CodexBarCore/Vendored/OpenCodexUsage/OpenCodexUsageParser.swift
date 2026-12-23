#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

public enum OpenCodexUsageParser {
    private static let newline = Data([0x0A])
    static let prefixDigestByteLimit = 64 * 1024

    struct ChangedUnderReadError: Error, Equatable {
        let path: String
    }

    @TaskLocal static var logReadRecorderForTesting: LogReadRecorder?
    @TaskLocal static var readSizeObserverForTesting: (@Sendable (Int) -> Void)?

    final class LogReadRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var bytesRead: Int64 = 0
        private var completeLines = 0

        func record(bytes: Int64, lines: Int) {
            self.lock.lock()
            self.bytesRead += bytes
            self.completeLines += lines
            self.lock.unlock()
        }

        func snapshot() -> (bytesRead: Int64, completeLines: Int) {
            self.lock.lock()
            defer { self.lock.unlock() }
            return (self.bytesRead, self.completeLines)
        }
    }

    static func withLogReadRecorderForTesting<T>(
        _ recorder: LogReadRecorder,
        operation: () throws -> T) rethrows -> T
    {
        try self.$logReadRecorderForTesting.withValue(recorder) {
            try operation()
        }
    }

    public static func parseLine(_ line: String) -> OpenCodexUsageEntry? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return nil }
        return self.parse(data)
    }

    public static func parse(_ data: Data) -> OpenCodexUsageEntry? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return self.parse(object)
    }

    public static func parseLines(_ text: String) -> [OpenCodexUsageEntry] {
        var result = JSONLParseResult(nextOffset: 0)
        self.parseJSONL(Data(text.utf8), into: &result)
        return result.entries
    }

    public static func parse(fileURL: URL, fileManager: FileManager = .default) throws -> [OpenCodexUsageEntry] {
        try self.parseLog(fileURL: fileURL, from: 0, fileManager: fileManager).entries
    }

    public static func parse(
        fileURL: URL,
        from offset: Int64,
        fileManager: FileManager = .default) throws -> (entries: [OpenCodexUsageEntry], nextOffset: Int64)
    {
        let parsed = try self.parseLog(fileURL: fileURL, from: offset, fileManager: fileManager)
        return (parsed.entries, parsed.nextOffset)
    }

    static func parseLog(
        fileURL: URL,
        from offset: Int64,
        fileManager _: FileManager,
        previousPrefixDigest: String? = nil) throws -> JSONLParseResult
    {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: fileURL)
        } catch {
            if Self.isConfirmedAbsence(error) {
                return JSONLParseResult(nextOffset: max(0, offset))
            }
            throw error
        }
        defer { try? handle.close() }

        var status = stat()
        guard fstat(handle.fileDescriptor, &status) == 0 else {
            throw Self.posixError(errno, path: fileURL.path)
        }
        let fileIdentity = "\(status.st_dev):\(status.st_ino)"
        let size = Int64(status.st_size)
        let startOffset = max(0, offset)
        if startOffset > size {
            throw ChangedUnderReadError(path: fileURL.path)
        }

        // Read the snapshotted extent in chunks. Keep only an unfinished record between reads;
        // mapping the file would instead risk SIGBUS if another process truncated it.
        var parsed = JSONLParseResult(nextOffset: startOffset, bytesRead: size - startOffset)
        var pending = Data()
        var prefix: Data?
        var readOffset = startOffset
        try handle.seek(toOffset: UInt64(startOffset))
        while readOffset < size {
            try autoreleasepool {
                let chunk = try Self.readExact(
                    handle, byteCount: min(64 * 1024, size - readOffset), path: fileURL.path)
                if readOffset == 0 { prefix = chunk }
                readOffset += Int64(chunk.count)
                guard let newline = chunk.range(of: Self.newline, options: .backwards)?.lowerBound else {
                    pending.append(chunk)
                    return
                }
                pending.append(chunk[...newline])
                self.parseJSONL(pending, into: &parsed)
                pending = Data(chunk[chunk.index(after: newline)...])
            }
        }
        self.parseJSONL(pending, into: &parsed)
        parsed.fileIdentity = fileIdentity
        // An unchanged cursor will not be written. For longer logs the store already
        // validates the same 64 KiB prefix before and after reading the tail.
        if let previousPrefixDigest, parsed.nextOffset == startOffset || startOffset >= Self.prefixDigestByteLimit {
            parsed.prefixDigest = previousPrefixDigest
        } else {
            parsed.prefixDigest = try Self.prefixDigest(
                handle: handle, fileData: prefix, nextOffset: parsed.nextOffset, path: fileURL.path)
        }
        self.logReadRecorderForTesting?.record(bytes: parsed.bytesRead, lines: parsed.completeLineCount)
        return parsed
    }

    struct JSONLParseResult: Equatable, Sendable {
        var entries: [OpenCodexUsageEntry] = []
        var nextOffset: Int64
        var bytesRead: Int64 = 0
        var completeLineCount = 0
        var newlineTerminatedEntryCount = 0
        var fileIdentity: String?
        var prefixDigest = ""

        var newlineTerminatedEntries: [OpenCodexUsageEntry] {
            if self.newlineTerminatedEntryCount == self.entries.count { return self.entries }
            return Array(self.entries.prefix(self.newlineTerminatedEntryCount))
        }
    }

    private static func parseJSONL(_ data: Data, into result: inout JSONLParseResult) {
        var lineStart = data.startIndex
        while let newlineIndex = data.range(of: Self.newline, in: lineStart..<data.endIndex)?.lowerBound {
            if let entry = self.parseLineData(data[lineStart..<newlineIndex]) {
                result.entries.append(entry)
            }
            result.completeLineCount += 1
            lineStart = data.index(after: newlineIndex)
        }
        result.newlineTerminatedEntryCount = result.entries.count
        result.nextOffset += Int64(data.distance(from: data.startIndex, to: lineStart))
        // Keep emitting a complete trailing record that has no terminating newline so a full parse
        // of the same bytes stays identical, but leave nextOffset at the last LF. Advancing to EOF
        // would desync incremental from a later append that glues bytes onto this record (`A` then
        // `AB\n`). The sqlite cache only stores newline-terminated rows; the pending record is
        // re-parsed on the next refresh.
        if lineStart < data.endIndex, let entry = self.parseLineData(data[lineStart..<data.endIndex]) {
            result.entries.append(entry)
            result.completeLineCount += 1
        }
    }

    private static func parseLineData(_ line: Data) -> OpenCodexUsageEntry? {
        guard let text = String(data: line, encoding: .utf8) else { return nil }
        return self.parseLine(text)
    }

    private static func parse(_ object: [String: Any]) -> OpenCodexUsageEntry? {
        guard let requestID = self.nonEmptyString(object["requestId"]),
              let timestamp = self.timestamp(object["timestamp"]),
              let provider = self.nonEmptyString(object["provider"]),
              let model = self.nonEmptyString(object["model"])
        else { return nil }
        let status = self.usageStatus(object["usageStatus"])
        let usage = self.usage(object["usage"])
        return OpenCodexUsageEntry(
            requestID: requestID,
            timestamp: timestamp,
            provider: provider,
            model: model,
            usageStatus: status,
            accountLogLabel: self.nonEmptyString(object["accountLogLabel"]),
            surface: self.nonEmptyString(object["surface"]),
            conversationID: self.nonEmptyString(object["conversationId"]),
            usage: usage,
            totalTokens: self.nonnegativeInt(object["totalTokens"]))
    }

    private static func usageStatus(_ value: Any?) -> OpenCodexUsageStatus {
        guard let raw = self.nonEmptyString(value),
              let status = OpenCodexUsageStatus(rawValue: raw)
        else { return .unreported }
        return status
    }

    private static func usage(_ value: Any?) -> OpenCodexTokenUsage? {
        guard let object = value as? [String: Any] else { return nil }
        let parsed = OpenCodexTokenUsage(
            inputTokens: self.nonnegativeInt(object["inputTokens"]),
            outputTokens: self.nonnegativeInt(object["outputTokens"]),
            cachedInputTokens: self.nonnegativeInt(object["cachedInputTokens"]),
            cacheReadInputTokens: self.nonnegativeInt(object["cacheReadInputTokens"]),
            cacheCreationInputTokens: self.nonnegativeInt(object["cacheCreationInputTokens"]),
            reasoningOutputTokens: self.nonnegativeInt(object["reasoningOutputTokens"]),
            totalTokens: self.nonnegativeInt(object["totalTokens"]))
        return parsed == OpenCodexTokenUsage() ? nil : parsed
    }

    private static func timestamp(_ value: Any?) -> Date? {
        if let number = value as? NSNumber {
            return self.date(fromEpoch: number.doubleValue)
        }
        if let raw = value as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let number = Double(trimmed) {
                return self.date(fromEpoch: number)
            }
            return CostUsageDateParser.parse(trimmed)
        }
        return nil
    }

    private static func date(fromEpoch value: Double) -> Date? {
        guard value.isFinite, value > 0 else { return nil }
        let seconds = value >= 1_000_000_000_000 ? value / 1000 : value
        return Date(timeIntervalSince1970: seconds)
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func nonnegativeInt(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber else { return nil }
        // Preserve exact integer payloads without trusting NSNumber's clamping `as? Int` bridge.
        if let integer = Int(number.stringValue) {
            return integer >= 0 ? integer : nil
        }
        guard let integer = Int(exactly: number.doubleValue.rounded(.towardZero)) else { return nil }
        return integer >= 0 ? integer : nil
    }

    private static func prefixDigest(
        handle: FileHandle,
        fileData: Data?,
        nextOffset: Int64,
        path: String) throws -> String
    {
        let length = min(Int64(Self.prefixDigestByteLimit), max(0, nextOffset))
        let prefix: Data
        if length == 0 {
            prefix = Data()
        } else if let fileData, Int64(fileData.count) >= length {
            prefix = Data(fileData.prefix(Int(length)))
        } else {
            try handle.seek(toOffset: 0)
            prefix = try Self.readExact(handle, byteCount: length, path: path)
        }
        return SHA256.hash(data: prefix).map { String(format: "%02x", $0) }.joined()
    }

    private static func readExact(_ handle: FileHandle, byteCount: Int64, path: String) throws -> Data {
        let count = Int(byteCount)
        self.readSizeObserverForTesting?(count)
        var data = Data()
        data.reserveCapacity(count)
        while data.count < count {
            let chunk = try handle.read(upToCount: count - data.count) ?? Data()
            if chunk.isEmpty {
                throw ChangedUnderReadError(path: path)
            }
            data.append(chunk)
        }
        return data
    }

    private static func isConfirmedAbsence(_ error: Error) -> Bool {
        var current: Error? = error
        while let err = current {
            let nsError = err as NSError
            if nsError.domain == NSPOSIXErrorDomain {
                return nsError.code == Int(ENOENT) || nsError.code == Int(ENOTDIR)
            }
            if nsError.domain == NSCocoaErrorDomain,
               nsError.code == CocoaError.fileReadNoSuchFile.rawValue
               || nsError.code == CocoaError.fileNoSuchFile.rawValue
            {
                return true
            }
            current = nsError.userInfo[NSUnderlyingErrorKey] as? Error
        }
        return false
    }

    private static func posixError(_ code: Int32, path: String) -> NSError {
        NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(code),
            userInfo: [NSFilePathErrorKey: path])
    }
}
