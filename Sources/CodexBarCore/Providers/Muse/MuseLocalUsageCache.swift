import Foundation

/// Per-file scan cache for Muse session logs.
///
/// Files read to EOF retain their events with device/inode identity and precise modification/change
/// timestamps. Root and timezone changes require a fresh scan; numeric totals never imply pricing.
struct MuseLocalUsageCache: Codable {
    struct DayTotals {
        var inputTokens = 0
        var outputTokens = 0
        var cacheReadTokens = 0
        var cacheWriteTokens = 0
        var reasoningTokens = 0
        var totalTokens = 0
        var pricedTokens = 0
        var requestCount = 0
        var models: [String: ModelTotals] = [:]
    }

    struct ModelTotals {
        var totalTokens = 0
        var estimatedRequests = 0
        var costUSD: Double?
    }

    /// One recorded turn, kept per event rather than pre-aggregated per file.
    ///
    /// Aggregating a file's turns before caching would make overlap unresolvable: a log holding one
    /// already-counted event alongside unique ones could only be taken whole or dropped whole, and
    /// dropping it would silently under-report. Per-event rows let deduplication skip exactly the
    /// repeated ids and keep the rest.
    struct Event: Codable, Equatable {
        var id: String
        var day: String
        var model: String
        var inputTokens: Int
        var outputTokens: Int
        var cacheReadTokens: Int
        var cacheWriteTokens: Int
        var reasoningTokens: Int
        var totalTokens: Int

        var isValid: Bool {
            !self.id.isEmpty && !self.model.isEmpty && self.inputTokens >= 0 && self.outputTokens >= 0
                && self.cacheReadTokens >= 0 && self.cacheReadTokens <= self.inputTokens
                && self.cacheWriteTokens >= 0 && self.cacheWriteTokens <= self.inputTokens
                && self.reasoningTokens >= 0 && self.reasoningTokens <= self.outputTokens
                && MuseLocalUsageReader.checkedAdd(self.inputTokens, self.outputTokens) == self.totalTokens
        }
    }

    struct FileEntry: Codable, Equatable {
        /// Only a stable read through EOF gets a reusable stamp, even when token coverage is partial.
        static let incomplete = FileEntry(stamp: nil, events: [], isComplete: false)

        var stamp: LocalUsageFileStamp?
        var events: [Event]
        var isComplete: Bool
        /// A nil bound means no recognized events were dropped on that side.
        var sinceDayKey: String?
        var untilDayKey: String?

        func covers(sinceDayKey requestedSince: String?, untilDayKey requestedUntil: String?) -> Bool {
            if let sinceDayKey {
                guard let requestedSince, requestedSince >= sinceDayKey else { return false }
            }
            if let untilDayKey {
                guard let requestedUntil, requestedUntil <= untilDayKey else { return false }
            }
            return true
        }
    }

    var version: Int
    var timeZoneIdentifier: String?
    var calendarIdentifier: String?
    var sessionsRoot: String?
    var lineByteLimit: Int?
    var files: [String: FileEntry] = [:]
}

enum MuseLocalUsageCacheIO {
    /// Artifact schema version; bump when the parser or the stored shape changes.
    private static let artifactVersion = 5
    private static let maximumBytes = 64 * 1024 * 1024

    static func cacheFileURL(cacheRoot: URL) -> URL {
        cacheRoot
            .appendingPathComponent("cost-usage", isDirectory: true)
            .appendingPathComponent("muse-sessions-v\(self.artifactVersion).json", isDirectory: false)
    }

    static func load(
        sessionsRoot: URL,
        cacheRoot: URL,
        calendar: Calendar = .current) -> MuseLocalUsageCache
    {
        let url = self.cacheFileURL(cacheRoot: cacheRoot)
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= self.maximumBytes,
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(MuseLocalUsageCache.self, from: data),
              decoded.version == Self.artifactVersion,
              // Day keys are timezone-dependent, so a moved machine must rebucket from scratch.
              decoded.timeZoneIdentifier == calendar.timeZone.identifier,
              decoded.calendarIdentifier == String(describing: calendar.identifier),
              decoded.sessionsRoot == sessionsRoot.standardizedFileURL.path,
              self.fitsEncodingBudget(decoded)
        else {
            return MuseLocalUsageCache(version: Self.artifactVersion)
        }
        return decoded
    }

    static func save(
        cache: MuseLocalUsageCache,
        sessionsRoot: URL,
        cacheRoot: URL,
        calendar: Calendar = .current,
        maximumBytes: Int = maximumBytes)
    {
        let url = self.cacheFileURL(cacheRoot: cacheRoot)
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var cache = cache
        cache.timeZoneIdentifier = calendar.timeZone.identifier
        cache.calendarIdentifier = String(describing: calendar.identifier)
        cache.sessionsRoot = sessionsRoot.standardizedFileURL.path
        guard self.fitsEncodingBudget(cache, maximumBytes: maximumBytes),
              let data = try? JSONEncoder().encode(cache), data.count <= maximumBytes
        else { return }
        try? data.write(to: url, options: [.atomic])
    }

    /// Conservative JSON upper bound, including worst-case string escaping, checked before encoding allocates Data.
    static func fitsEncodingBudget(_ cache: MuseLocalUsageCache, maximumBytes: Int = maximumBytes) -> Bool {
        var remaining = maximumBytes
        func charge(_ overhead: Int, strings: [String]) -> Bool {
            guard remaining >= overhead else { return false }
            remaining -= overhead
            for string in strings {
                let bytes = string.utf8.count.multipliedReportingOverflow(by: 6)
                guard !bytes.overflow, bytes.partialValue <= remaining else { return false }
                remaining -= bytes.partialValue
            }
            return true
        }
        guard charge(1024, strings: [
            cache.sessionsRoot ?? "", cache.timeZoneIdentifier ?? "", cache.calendarIdentifier ?? "",
        ]) else { return false }
        for (path, file) in cache.files {
            guard charge(1024, strings: [
                path, file.stamp?.identity ?? "", file.sinceDayKey ?? "", file.untilDayKey ?? "",
            ]) else { return false }
            for event in file.events {
                guard charge(512, strings: [event.id, event.day, event.model]) else { return false }
            }
        }
        return true
    }
}
