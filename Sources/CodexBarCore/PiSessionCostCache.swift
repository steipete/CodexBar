import Foundation

enum PiSessionCostCacheIO {
    /// Artifact schema version. Pricing changes are tracked separately by `pricingKey`.
    /// v11 packs the replies, which requires one full reparse. Releases up to 0.88.3 keep using their v10 file.
    static let artifactVersion = 11

    private static func defaultCacheRoot() -> URL {
        let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        return root.appendingPathComponent("CodexBar", isDirectory: true)
    }

    static func cacheFileURL(cacheRoot: URL? = nil, version: Int = Self.artifactVersion) -> URL {
        let root = cacheRoot ?? self.defaultCacheRoot()
        return root
            .appendingPathComponent("cost-usage", isDirectory: true)
            .appendingPathComponent("pi-sessions-v\(version).json", isDirectory: false)
    }

    static func load(cacheRoot: URL? = nil) -> PiSessionCostCache {
        let url = self.cacheFileURL(cacheRoot: cacheRoot)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(PiSessionCostCache.self, from: data),
              decoded.version == Self.artifactVersion
        else {
            return self.scopeOfReleasedCache(cacheRoot: cacheRoot)
        }
        return decoded
    }

    /// Only the last cache still knows the session folders of processes that have ended.
    private static func scopeOfReleasedCache(cacheRoot: URL?) -> PiSessionCostCache {
        struct Scope: Decodable {
            let timeZoneIdentifier: String?
            let sessionRootsFingerprint: String?
        }
        var cache = PiSessionCostCache()
        if let data = try? Data(contentsOf: self.cacheFileURL(cacheRoot: cacheRoot, version: 10)),
           let scope = try? JSONDecoder().decode(Scope.self, from: data)
        {
            cache.timeZoneIdentifier = scope.timeZoneIdentifier
            cache.sessionRootsFingerprint = scope.sessionRootsFingerprint
        }
        return cache
    }

    static func save(
        cache: PiSessionCostCache,
        cacheRoot: URL? = nil,
        calendar: Calendar = .current)
    {
        let url = self.cacheFileURL(cacheRoot: cacheRoot)
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var cache = cache
        cache.timeZoneIdentifier = calendar.timeZone.identifier
        guard let data = try? JSONEncoder().encode(cache) else { return }
        // Write at the final path: FileManager replacement can lose the destination on Linux.
        try? data.write(to: url, options: [.atomic])
    }
}

struct PiSessionCostCache: Codable {
    var version: Int
    var lastScanUnixMs: Int64 = 0
    var scanSinceKey: String?
    var scanUntilKey: String?
    var timeZoneIdentifier: String?
    var pricingKey: String?
    var sessionRootsFingerprint: String?
    var daysByProvider: [String: [String: [String: PiPackedUsage]]] = [:]
    /// Deduped usage per session key; written only by the rebuild that writes `daysByProvider`.
    var sessions: [String: PiSessionUsage] = [:]
    var files: [String: PiSessionFileUsage] = [:]

    init(version: Int = PiSessionCostCacheIO.artifactVersion) {
        self.version = version
    }
}

struct PiSessionUsage: Codable, Equatable {
    var projectPath: String?
    /// Pi `--…--` project folder name, kept only when the header has no usable `cwd`.
    var projectSlug: String?
    var title: String?
    var lastActivityUnixMs: Int64
    var contributions: [String: [String: [String: PiPackedUsage]]]
}

/// The replies of a file that a scan left out, as the days closest to its period. A later scan has to read the file
/// again only if its period reaches one of them.
struct PiSkippedDays: Codable, Equatable {
    var lastBefore: String?
    var firstAfter: String?

    mutating func skip(_ day: String, outside range: CostUsageScanner.CostUsageDayRange) {
        if day < range.scanSinceKey {
            self.lastBefore = max(self.lastBefore ?? day, day)
        } else {
            self.firstAfter = min(self.firstAfter ?? day, day)
        }
    }

    func isReached(by range: CostUsageScanner.CostUsageDayRange) -> Bool {
        if let lastBefore, lastBefore >= range.scanSinceKey { return true }
        if let firstAfter, firstAfter <= range.scanUntilKey { return true }
        return false
    }
}

struct PiSessionFileUsage: Codable {
    var mtimeUnixMs: Int64
    var size: Int64
    var parsedBytes: Int64
    var fileIdentity: String
    var sessionID: String?
    var projectPath: String?
    var title: String?
    var lastModelContext: PiModelContext?
    /// Newest assistant reply in the scan window; nil when no reply has a timestamp.
    var lastAssistantUnixMs: Int64?
    /// What the file adds as the only one of its session.
    var contributions: [String: [String: [String: PiPackedUsage]]] = [:]
    /// The part of it without entry IDs.
    var unkeyedContributions: [String: [String: [String: PiPackedUsage]]] = [:]
    var replies = PiSessionReplies([:])
    var unsupportedAssistantDayKeys: Set<String> = []
    var hasUndatedUnsupportedAssistant = false
    var skippedDays = PiSkippedDays()

    var requiresFullReparseOnChange: Bool {
        self.hasUndatedUnsupportedAssistant || !self.unsupportedAssistantDayKeys.isEmpty ||
            self.contributions.values.contains { days in
                days.values.contains { models in
                    models.values.contains { ($0.usageSampleCount ?? 0) > $0.costSampleCount }
                }
            }
    }
}

struct PiModelContext: Codable, Equatable {
    var providerRawValue: String
    var modelName: String
    var isUnsupportedBackend: Bool = false
}

struct PiPackedUsage: Codable, Equatable {
    var inputTokens: Int = 0
    var cacheReadTokens: Int = 0
    var cacheWriteTokens: Int = 0
    var outputTokens: Int = 0
    var totalTokens: Int = 0
    var costNanos: Int64 = 0
    var costSampleCount: Int = 0
    var usageSampleCount: Int?

    var isZero: Bool {
        self.inputTokens == 0
            && self.cacheReadTokens == 0
            && self.cacheWriteTokens == 0
            && self.outputTokens == 0
            && self.totalTokens == 0
            && self.costNanos == 0
            && self.costSampleCount == 0
            && (self.usageSampleCount ?? 0) == 0
    }
}
