import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

public enum CookieAuthenticationFailurePolicy: String, Codable, Equatable, Sendable {
    case stopFallback
}

public struct CookieHeaderCacheEntry: Codable, Equatable, Sendable {
    public let cookieHeader: String
    public let storedAt: Date
    public let sourceLabel: String
    public let authenticationFailurePolicy: CookieAuthenticationFailurePolicy?

    public init(
        cookieHeader: String,
        storedAt: Date,
        sourceLabel: String,
        authenticationFailurePolicy: CookieAuthenticationFailurePolicy? = nil)
    {
        (self.cookieHeader, self.storedAt) = (cookieHeader, storedAt)
        (self.sourceLabel, self.authenticationFailurePolicy) = (sourceLabel, authenticationFailurePolicy)
    }
}

public struct CookieRefreshReadSuppressionGate: Sendable {
    fileprivate let token: UUID
}

public struct CookieRefreshCommitSummary: Equatable, Sendable {
    public let stagedCount: Int
    public let committedCount: Int
    public let failedCount: Int
}

private enum CookieRefreshStagedMutation: Sendable {
    case store(CookieHeaderCacheEntry, (@Sendable () -> Void)? = nil)
    case clear
}

private struct CookieRefreshSuppressionState: Sendable {
    let provider: UsageProvider
    var stagedMutations: [KeychainCacheStore.Key: CookieRefreshStagedMutation] = [:]
    var validatedNonpersistentSession = false
}

private enum CookieRefreshReadResolution {
    case noGate
    case visible(CookieHeaderCacheEntry?)
}

public enum CookieHeaderCache {
    public typealias AuthenticationFailurePolicy = CookieAuthenticationFailurePolicy

    public enum Scope: Sendable, Equatable {
        case managedAccount(UUID)
        case managedStoreUnreadable
        case profileHome(String)
        case providerVariant(String)

        public var isolationIdentifier: String {
            switch self {
            case let .managedAccount(accountID):
                return "managed.\(accountID.uuidString.lowercased())"
            case .managedStoreUnreadable:
                return "managed-store-unreadable"
            case let .profileHome(path):
                let standardized = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
                return "profile-home.\(Self.digest(standardized))"
            case let .providerVariant(variant):
                return "provider-variant.\(Self.digest(variant))"
            }
        }

        private static func digest(_ value: String) -> String {
            #if canImport(CryptoKit)
            return SHA256.hash(data: Data(value.utf8))
                .map { String(format: "%02x", $0) }
                .joined()
            #else
            let digest = value.utf8.reduce(UInt64(14_695_981_039_346_656_037)) { partial, byte in
                (partial ^ UInt64(byte)) &* 1_099_511_628_211
            }
            return String(digest, radix: 16)
            #endif
        }
    }

    public typealias Entry = CookieHeaderCacheEntry

    public struct ClearSummary: Equatable, Sendable {
        public let clearedCount: Int
        public let failedCount: Int

        public init(clearedCount: Int, failedCount: Int) {
            self.clearedCount = clearedCount
            self.failedCount = failedCount
        }
    }

    public struct ConditionalMutationGate: Sendable {
        fileprivate let coordinator: ConditionalMutationCoordinator
        fileprivate let key: KeychainCacheStore.Key
        fileprivate let token: UUID
    }

    /// Coordinates interactive credential mutations with conditional background cache writes.
    /// Production flows share one instance; tests can inject a private coordinator to isolate concurrent suites.
    package final class ConditionalMutationCoordinator: @unchecked Sendable {
        fileprivate let lock = NSLock()
        fileprivate var gates: [KeychainCacheStore.Key: ConditionalMutationGateState] = [:]

        package static let shared = ConditionalMutationCoordinator()

        package init() {}
    }

    private static let log = CodexBarLog.logger(LogCategories.cookieCache)
    private struct DisplaySnapshot {
        let entry: Entry?
        let refreshAfter: Date
    }

    private enum LoadOutcome {
        case authoritative(Entry?, loadedFromLegacy: Bool)
        case interactionRequired
        case temporarilyUnavailable

        var entry: Entry? {
            if case let .authoritative(entry, _) = self { return entry }
            return nil
        }
    }

    private static let legacyMutationLock = NSLock()
    private static let refreshReadSuppressionLock = NSLock()
    private nonisolated(unsafe) static var refreshReadSuppressions:
        [UUID: CookieRefreshSuppressionState] = [:]
    fileprivate struct ConditionalMutationGateState {
        var generation: UInt64 = 0
        var activeTokens: Set<UUID> = []
    }

    private static let displayCacheLock = NSLock()
    private nonisolated(unsafe) static var displayCache: [KeychainCacheStore.Key: DisplaySnapshot] = [:]
    private nonisolated(unsafe) static var displayGenerations: [KeychainCacheStore.Key: UInt64] = [:]
    private nonisolated(unsafe) static var displayRevalidationsInFlight: Set<KeychainCacheStore.Key> = []
    private nonisolated(unsafe) static var legacyMigrationsInFlight: Set<UsageProvider> = []
    private static let displayStalenessInterval: TimeInterval = 30
    private static let displayUnavailableRetryInterval: TimeInterval = 1
    #if DEBUG
    @TaskLocal private static var taskLegacyBaseURLOverride: URL?
    @TaskLocal static var taskDisplayStalenessIntervalOverride: TimeInterval?
    @TaskLocal static var taskDisplayUnavailableRetryIntervalOverride: TimeInterval?
    @TaskLocal private static var legacyRemovalFailureOverride = false
    #endif

    /// Settings rows render the "Cached: …" cookie label inside SwiftUI body evaluations, which
    /// run repeatedly within a single AppKit layout pass. Each `load` pays a synchronous
    /// securityd round-trip and decrypt, so display paths use this memoized variant instead: it
    /// returns the last known entry immediately and revalidates a stale snapshot off the calling
    /// path. In-process `store` and `clear` calls update the snapshot synchronously; only the
    /// first lookup per key pays the keychain read.
    public static func loadForDisplay(provider: UsageProvider, scope: Scope? = nil) -> Entry? {
        let key = self.key(for: provider, scope: scope)
        let (cached, generation) = self.beginDisplayRead(key: key)
        guard let cached else {
            return self.readDisplaySnapshot(provider: provider, scope: scope, key: key, generation: generation)
        }
        if Date() >= cached.refreshAfter,
           self.displayCacheLock.withLock({ self.displayRevalidationsInFlight.insert(key).inserted })
        {
            Task(priority: .utility) {
                _ = self.readDisplaySnapshot(
                    provider: provider, scope: scope, key: key, generation: generation, revalidating: true)
                _ = self.displayCacheLock.withLock { self.displayRevalidationsInFlight.remove(key) }
            }
        }
        return cached.entry
    }

    /// Registers the key before the Keychain read starts so `clearAll` can invalidate an
    /// in-flight first population even when no display snapshot exists yet.
    private static func beginDisplayRead(key: KeychainCacheStore.Key) -> (DisplaySnapshot?, UInt64) {
        self.displayCacheLock.lock()
        defer { self.displayCacheLock.unlock() }
        let generation = self.displayGenerations[key] ?? 0
        self.displayGenerations[key] = generation
        return (self.displayCache[key], generation)
    }

    private static func readDisplaySnapshot(
        provider: UsageProvider,
        scope: Scope?,
        key: KeychainCacheStore.Key,
        generation: UInt64,
        revalidating: Bool = false) -> Entry?
    {
        let outcome = self.loadOutcome(provider: provider, scope: scope, legacy: .display)
        let committed = self.commitDisplaySnapshotIfCurrent(
            key: key, outcome: outcome, generation: generation, revalidating: revalidating)
        if case .authoritative(_, loadedFromLegacy: true) = outcome {
            self.scheduleLegacyMigration(provider: provider)
        }
        return committed
    }

    private static func scheduleLegacyMigration(provider: UsageProvider) {
        guard self.displayCacheLock.withLock({ self.legacyMigrationsInFlight.insert(provider).inserted })
        else { return }
        Task(priority: .utility) {
            _ = self.migrateLegacyEntryIfNeeded(provider: provider)
            _ = self.displayCacheLock.withLock {
                self.legacyMigrationsInFlight.remove(provider)
            }
        }
    }

    /// Keychain reads for the display cache happen outside the lock, so a concurrent `store` or
    /// `clear` can publish newer state before the read commits. Each mutation bumps the per-key
    /// generation; a read only commits if the generation it started from is still current, and
    /// otherwise returns whatever newer snapshot won the race.
    private static func commitDisplaySnapshotIfCurrent(
        key: KeychainCacheStore.Key,
        outcome: LoadOutcome,
        generation: UInt64,
        revalidating: Bool = false) -> Entry?
    {
        self.displayCacheLock.withLock {
            let current = self.displayCache[key]
            guard self.displayGenerations[key, default: 0] == generation else { return current?.entry }
            if case let .authoritative(entry, _) = outcome {
                self.displayCache[key] = self.authoritativeDisplaySnapshot(entry: entry)
                return entry
            }
            // A failed first read cannot replace a concurrent population. A retry needs an existing entry.
            guard revalidating == (current != nil) else { return current?.entry }
            let deadline: Date = if case .interactionRequired = outcome {
                // Use the cache owner's existing deadline so display reads never extend the cooldown.
                KeychainCacheStore.interactionRequiredRetryDate(for: key) ?? Date()
            } else {
                Date().addingTimeInterval(self.currentDisplayUnavailableRetryInterval)
            }
            self.displayCache[key] = DisplaySnapshot(entry: current?.entry, refreshAfter: deadline)
            return current?.entry
        }
    }

    private static func updateDisplaySnapshot(key: KeychainCacheStore.Key, entry: Entry?) {
        self.displayCacheLock.lock()
        self.displayCache[key] = self.authoritativeDisplaySnapshot(entry: entry)
        self.displayGenerations[key, default: 0] += 1
        self.displayCacheLock.unlock()
    }

    private static func invalidateDisplaySnapshot(key: KeychainCacheStore.Key) {
        self.displayCacheLock.lock()
        self.displayCache.removeValue(forKey: key)
        self.displayGenerations[key, default: 0] += 1
        self.displayCacheLock.unlock()
    }

    private static func authoritativeDisplaySnapshot(entry: Entry?) -> DisplaySnapshot {
        DisplaySnapshot(entry: entry, refreshAfter: Date().addingTimeInterval(self.currentDisplayStalenessInterval))
    }

    private static var currentDisplayStalenessInterval: TimeInterval {
        #if DEBUG
        if let taskOverride = self.taskDisplayStalenessIntervalOverride {
            return taskOverride
        }
        #endif
        return self.displayStalenessInterval
    }

    private static var currentDisplayUnavailableRetryInterval: TimeInterval {
        #if DEBUG
        if let taskOverride = self.taskDisplayUnavailableRetryIntervalOverride {
            return taskOverride
        }
        #endif
        return self.displayUnavailableRetryInterval
    }

    #if DEBUG
    static func displayIntervalsForTesting() -> (staleness: TimeInterval, unavailableRetry: TimeInterval) {
        (self.currentDisplayStalenessInterval, self.currentDisplayUnavailableRetryInterval)
    }

    static func resetDisplayCacheForTesting() {
        self.displayCacheLock.lock()
        self.displayCache.removeAll()
        self.displayGenerations.removeAll()
        self.displayRevalidationsInFlight.removeAll()
        self.legacyMigrationsInFlight.removeAll()
        self.displayCacheLock.unlock()
    }

    static func beginDisplayReadGenerationForTesting(provider: UsageProvider, scope: Scope? = nil) -> UInt64 {
        self.beginDisplayRead(key: self.key(for: provider, scope: scope)).1
    }

    static func currentDisplayEntryForTesting(provider: UsageProvider, scope: Scope? = nil) -> Entry? {
        self.displayCacheLock.withLock { self.displayCache[self.key(for: provider, scope: scope)]?.entry }
    }

    static func withLegacyRemovalFailureForTesting<T>(_ operation: () throws -> T) rethrows -> T {
        try self.$legacyRemovalFailureOverride.withValue(true) {
            try operation()
        }
    }

    @discardableResult
    static func commitDisplaySnapshotIfCurrentForTesting(
        provider: UsageProvider,
        scope: Scope? = nil,
        entry: Entry?,
        generation: UInt64) -> Entry?
    {
        self.commitDisplaySnapshotIfCurrent(
            key: self.key(for: provider, scope: scope),
            outcome: .authoritative(entry, loadedFromLegacy: false),
            generation: generation)
    }
    #endif

    private enum LegacyRead {
        case display
        case migrate
        case alreadyLocked
    }

    public static func load(provider: UsageProvider, scope: Scope? = nil) -> Entry? {
        self.loadOutcome(provider: provider, scope: scope, legacy: .migrate).entry
    }

    static func loadSerialized(provider: UsageProvider, scope: Scope? = nil) -> Entry? {
        self.withLegacyMutationLock("Cookie cache serialized load failed", failure: nil) {
            self.loadOutcome(provider: provider, scope: scope, legacy: .alreadyLocked).entry
        }
    }

    private static func loadOutcome(
        provider: UsageProvider,
        scope: Scope?,
        legacy: LegacyRead) -> LoadOutcome
    {
        let key = self.key(for: provider, scope: scope)
        let result = KeychainCacheStore.load(key: key, as: Entry.self)
        if case let .visible(visible) = self.resolveRefreshRead(key: key) {
            return .authoritative(visible, loadedFromLegacy: false)
        }
        let log = legacy == .alreadyLocked ? nil : self.log
        switch result {
        case let .found(entry):
            log?.debug("Cookie cache hit", metadata: ["provider": provider.rawValue])
            return .authoritative(entry, loadedFromLegacy: false)
        case .temporarilyUnavailable:
            log?.debug("Cookie cache temporarily unavailable", metadata: ["provider": provider.rawValue])
            return .temporarilyUnavailable
        case .interactionRequired:
            log?.debug("Cookie cache requires interaction", metadata: ["provider": provider.rawValue])
            return .interactionRequired
        case .invalid:
            log?.warning("Cookie cache invalid; clearing", metadata: ["provider": provider.rawValue])
            KeychainCacheStore.clear(key: key)
        case .missing:
            log?.debug("Cookie cache miss", metadata: ["provider": provider.rawValue])
        }

        guard scope == nil else { return .authoritative(nil, loadedFromLegacy: false) }
        switch legacy {
        case .migrate:
            return .authoritative(self.migrateLegacyEntryIfNeeded(provider: provider), loadedFromLegacy: false)
        case .alreadyLocked:
            return .authoritative(self.migrateLegacyEntryIfNeededLocked(provider: provider), loadedFromLegacy: false)
        case .display:
            let entry = self.loadLegacyEntry(for: provider)
            return .authoritative(entry, loadedFromLegacy: entry != nil)
        }
    }

    /// Re-reads both stores while serialized with global cookie mutations. A display-triggered
    /// migration may be queued before a clear, so using the captured legacy entry here would
    /// otherwise allow the delayed task to restore credentials the user just removed.
    private static func migrateLegacyEntryIfNeeded(provider: UsageProvider) -> Entry? {
        self.withLegacyMutationLock("Cookie cache migration lock failed", failure: nil) {
            self.migrateLegacyEntryIfNeededLocked(provider: provider)
        }
    }

    private static func migrateLegacyEntryIfNeededLocked(provider: UsageProvider) -> Entry? {
        let key = self.key(for: provider, scope: nil)
        switch KeychainCacheStore.load(key: key, as: Entry.self) {
        case let .found(entry):
            _ = self.removeLegacyEntry(for: provider)
            return entry
        case .interactionRequired, .temporarilyUnavailable:
            return nil
        case .invalid:
            KeychainCacheStore.clear(key: key)
        case .missing:
            break
        }

        guard let legacy = self.loadLegacyEntry(for: provider) else { return nil }
        if KeychainCacheStore.storeResult(key: key, entry: legacy),
           self.removeLegacyEntry(for: provider) == .removed
        {
            self.log.debug("Cookie cache migrated from legacy store", metadata: ["provider": provider.rawValue])
        }
        return legacy
    }

    public static func store(
        provider: UsageProvider,
        scope: Scope? = nil,
        cookieHeader: String,
        sourceLabel: String,
        now: Date = Date())
    {
        guard let normalized = CookieHeaderNormalizer.normalize(cookieHeader) else {
            self.clear(provider: provider, scope: scope)
            return
        }
        let entry = Entry(cookieHeader: normalized, storedAt: now, sourceLabel: sourceLabel)
        self.withLegacyMutationLock("Cookie cache store lock failed", failure: ()) {
            _ = self.storeLocked(entry: entry, provider: provider, scope: scope)
        }
    }

    /// Stores only while the cache still matches the entry observed before an asynchronous refresh.
    /// A nil expected entry means the cache must still be empty.
    @discardableResult
    static func storeIfCurrent(
        provider: UsageProvider,
        scope: Scope? = nil,
        expected: Entry?,
        cookieHeader: String,
        sourceLabel: String,
        now: Date = Date(),
        onCommit: (@Sendable () -> Void)? = nil) -> Bool
    {
        guard let normalized = CookieHeaderNormalizer.normalize(cookieHeader) else { return false }
        let entry = Entry(cookieHeader: normalized, storedAt: now, sourceLabel: sourceLabel)
        return self.withLegacyMutationLock("Cookie cache conditional store lock failed", failure: false) {
            guard self.currentEntryMatches(expected, provider: provider, scope: scope) else { return false }
            return self.storeLocked(entry: entry, provider: provider, scope: scope, onCommit: onCommit)
        }
    }

    /// Clears only while the cache still matches the entry that produced a failed asynchronous refresh.
    @discardableResult
    static func clearIfCurrent(
        provider: UsageProvider,
        scope: Scope? = nil,
        expected: Entry?,
        onClear: (@Sendable () -> Void)? = nil) -> Bool
    {
        self.withLegacyMutationLock("Cookie cache conditional clear lock failed", failure: false) {
            guard self.currentEntryMatches(expected, provider: provider, scope: scope) else { return false }
            if self.stageRefreshMutation(.clear, key: self.key(for: provider, scope: scope)) { return true }
            // Keep the expected Keychain row intact when legacy cleanup fails so fallback can replace it.
            if scope == nil, self.removeLegacyEntry(for: provider) == .failed {
                return false
            }
            let key = self.key(for: provider, scope: scope)
            let result = KeychainCacheStore.clearResult(key: key)
            guard result != .failed else { return false }
            self.updateDisplaySnapshot(key: key, entry: nil)
            onClear?()
            return true
        }
    }

    @discardableResult
    public static func clear(provider: UsageProvider, scope: Scope? = nil) -> Int {
        self.clearDetailed(provider: provider, scope: scope).clearedCount
    }

    public static func clearDetailed(provider: UsageProvider, scope: Scope? = nil) -> ClearSummary {
        self.withLegacyMutationLock(
            "Cookie cache clear lock failed",
            failure: ClearSummary(clearedCount: 0, failedCount: 1))
        {
            let key = self.key(for: provider, scope: scope)
            if self.stageRefreshMutation(.clear, key: key) {
                return ClearSummary(clearedCount: 1, failedCount: 0)
            }
            let summary = self.clearKeys([key], legacyProviders: scope == nil ? [provider] : [])
            self.log.debug("Cookie cache cleared", metadata: ["provider": provider.rawValue])
            return summary
        }
    }

    /// Clears all cookie cache scopes for one provider, including managed Codex account scopes.
    /// Returns keychain/legacy removal and failure counts.
    @discardableResult
    public static func clearAllScopes(provider: UsageProvider) -> Int {
        self.clearAllScopesDetailed(provider: provider).clearedCount
    }

    public static func clearAllScopesDetailed(provider: UsageProvider) -> ClearSummary {
        self.withLegacyMutationLock(
            "Cookie cache clearAllScopes lock failed",
            failure: ClearSummary(clearedCount: 0, failedCount: 1))
        {
            let (enumerated, failed) = self.cookieKeys()
            var seen = Set<KeychainCacheStore.Key>()
            let keys = (enumerated + [self.key(for: provider, scope: nil)]).filter {
                self.key($0, belongsTo: provider) && seen.insert($0).inserted
            }
            let summary = self.clearKeys(keys, legacyProviders: [provider], enumerationFailed: failed)
            self.log.debug("Cookie cache clearAllScopes completed", metadata: [
                "provider": provider.rawValue,
                "cleared": "\(summary.clearedCount)",
            ])
            return summary
        }
    }

    /// Clears cookie caches for all providers, including corrupt/invalid entries.
    /// Returns keychain/legacy removal and failure counts.
    @discardableResult
    public static func clearAll() -> Int {
        self.clearAllDetailed().clearedCount
    }

    public static func clearAllDetailed() -> ClearSummary {
        self.withLegacyMutationLock(
            "Cookie cache clearAll lock failed",
            failure: ClearSummary(clearedCount: 0, failedCount: 1))
        {
            let knownDisplayKeys = self.displayCacheLock.withLock {
                Set(self.displayCache.keys).union(self.displayGenerations.keys)
            }
            let (enumerated, failed) = self.cookieKeys()
            let summary = self.clearKeys(
                Set(enumerated).union(knownDisplayKeys),
                legacyProviders: UsageProvider.allCases,
                enumerationFailed: failed)
            self.log.debug("Cookie cache clearAll completed", metadata: ["cleared": "\(summary.clearedCount)"])
            return summary
        }
    }

    private static func clearKeys(
        _ keys: some Sequence<KeychainCacheStore.Key>,
        legacyProviders: [UsageProvider],
        enumerationFailed: Bool = false) -> ClearSummary
    {
        var cleared = 0
        var failedKeys = Set<KeychainCacheStore.Key>()
        for key in keys {
            let result = KeychainCacheStore.clearResult(key: key)
            if result == .removed {
                cleared += 1
            }
            if result != .failed {
                self.updateDisplaySnapshot(key: key, entry: nil)
            } else {
                failedKeys.insert(key)
            }
        }
        var legacyFailures = 0
        for provider in legacyProviders {
            switch self.removeLegacyEntry(for: provider) {
            case .removed:
                cleared += 1
                let globalKey = self.key(for: provider, scope: nil)
                if failedKeys.contains(globalKey) {
                    self.invalidateDisplaySnapshot(key: globalKey)
                }
            case .failed:
                legacyFailures += 1
            case .missing:
                break
            }
        }
        return ClearSummary(
            clearedCount: cleared,
            failedCount: failedKeys.count + (enumerationFailed ? 1 : 0) + legacyFailures)
    }

    private static func cookieKeys() -> ([KeychainCacheStore.Key], Bool) {
        switch KeychainCacheStore.keysResult(category: "cookie") {
        case let .found(keys): (keys, false)
        case .temporarilyUnavailable, .failed: ([], true)
        }
    }

    static func load(from url: URL) -> Entry? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Entry.self, from: data)
    }

    #if DEBUG
    static func store(_ entry: Entry, to url: URL) {
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(entry)
            try CredentialFileWriter.writePrivate(data, to: url)
        } catch {
            self.log.error("Failed to persist cookie cache: \(error)")
        }
    }

    static func withLegacyBaseURLOverrideForTesting<T>(
        _ url: URL?,
        operation: () throws -> T) rethrows -> T
    {
        try self.$taskLegacyBaseURLOverride.withValue(url) {
            try operation()
        }
    }

    static func withLegacyBaseURLOverrideForTesting<T>(
        _ url: URL?,
        isolation _: isolated (any Actor)? = #isolation,
        operation: () async throws -> T) async rethrows -> T
    {
        try await self.$taskLegacyBaseURLOverride.withValue(url) {
            try await operation()
        }
    }

    static func hasLegacyEntryForTesting(provider: UsageProvider) -> Bool {
        self.loadLegacyEntry(for: provider) != nil
    }

    static func legacyURLForTesting(provider: UsageProvider) -> URL {
        self.legacyURL(for: provider)
    }

    static func hasKeychainEntryForTesting(provider: UsageProvider, scope: Scope? = nil) -> Bool {
        let key = self.key(for: provider, scope: scope)
        switch KeychainCacheStore.load(key: key, as: Entry.self) {
        case .found, .invalid:
            return true
        case .interactionRequired, .missing, .temporarilyUnavailable:
            return false
        }
    }

    static func migrateLegacyEntryIfNeededForTesting(provider: UsageProvider) -> Entry? {
        self.migrateLegacyEntryIfNeeded(provider: provider)
    }
    #endif

    private static func withLegacyMutationLock<T>(
        _ failureMessage: String,
        failure: @autoclosure () -> T,
        _ operation: () -> T) -> T
    {
        do {
            return try self.legacyMutationLock.withLock {
                let lockURL = self.legacyMutationLockURL
                try FileManager.default.createDirectory(
                    at: lockURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true)
                let fd = open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
                guard fd >= 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                defer {
                    _ = flock(fd, LOCK_UN)
                    close(fd)
                }
                while flock(fd, LOCK_EX) != 0 {
                    guard errno == EINTR else {
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                }
                return operation()
            }
        } catch {
            self.log.error("\(failureMessage): \(error)")
            return failure()
        }
    }

    private static var legacyMutationLockURL: URL {
        let base = self.currentLegacyBaseURLOverride ?? self.defaultLegacyBaseURL
        return base.appendingPathComponent("cookie-cache.lock")
    }

    private static func removeLegacyEntry(for provider: UsageProvider) -> KeychainCacheStore.ClearResult {
        let url = self.legacyURL(for: provider)
        #if DEBUG
        if self.legacyRemovalFailureOverride {
            return .failed
        }
        #endif
        let existed = FileManager.default.fileExists(atPath: url.path)
        do {
            try FileManager.default.removeItem(at: url)
            return existed ? .removed : .missing
        } catch {
            if (error as NSError).code != NSFileNoSuchFileError {
                Self.log.error("Failed to remove cookie cache (\(provider.rawValue)): \(error)")
                return .failed
            }
            return .missing
        }
    }

    private static func loadLegacyEntry(for provider: UsageProvider) -> Entry? {
        self.load(from: self.legacyURL(for: provider))
    }

    private static func legacyURL(for provider: UsageProvider) -> URL {
        let base = self.currentLegacyBaseURLOverride ?? self.defaultLegacyBaseURL
        return base.appendingPathComponent("\(provider.rawValue)-cookie.json")
    }

    private static var currentLegacyBaseURLOverride: URL? {
        #if DEBUG
        if let taskOverride = self.taskLegacyBaseURLOverride {
            return taskOverride
        }
        #endif
        return nil
    }

    private static var defaultLegacyBaseURL: URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        return base.appendingPathComponent("CodexBar", isDirectory: true)
    }

    private static func key(for provider: UsageProvider, scope: Scope?) -> KeychainCacheStore.Key {
        KeychainCacheStore.Key.cookie(provider: provider.instanceID, scopeIdentifier: scope?.isolationIdentifier)
    }
}

extension CookieHeaderCache {
    private static func currentEntryMatches(_ expected: Entry?, provider: UsageProvider, scope: Scope?) -> Bool {
        self.currentObservationMatch(.authoritative(expected), provider: provider, scope: scope) == .matches
    }

    @discardableResult
    private static func storeLocked(
        entry: Entry,
        provider: UsageProvider,
        scope: Scope?,
        onCommit: (@Sendable () -> Void)? = nil) -> Bool
    {
        let key = self.key(for: provider, scope: scope)
        if self.stageRefreshMutation(.store(entry, onCommit), key: key) {
            self.log.debug("Cookie cache refresh staged", metadata: [
                "provider": provider.rawValue,
                "source": entry.sourceLabel,
            ])
            return true
        }
        guard entry.authenticationFailurePolicy == .stopFallback
            || !self.hasPinnedEntry(provider: provider, scope: scope),
            KeychainCacheStore.storeResult(key: key, entry: entry) else { return false }
        self.updateDisplaySnapshot(key: key, entry: entry)
        if scope == nil {
            _ = self.removeLegacyEntry(for: provider)
        }
        onCommit?()
        self.log.debug("Cookie cache stored", metadata: ["provider": provider.rawValue, "source": entry.sourceLabel])
        return true
    }

    /// Hides current entries and stages refresh mutations in memory. The caller explicitly commits
    /// staged replacements after successful validation; process interruption leaves persisted entries intact.
    public static func beginRefreshReadSuppression(provider: UsageProvider) -> CookieRefreshReadSuppressionGate? {
        let token = UUID()
        return self.refreshReadSuppressionLock.withLock {
            guard !self.refreshReadSuppressions.values.contains(where: { $0.provider == provider }) else {
                return nil
            }
            self.refreshReadSuppressions[token] = CookieRefreshSuppressionState(provider: provider)
            return CookieRefreshReadSuppressionGate(token: token)
        }
    }

    static func markNonpersistentRefreshValidated(provider: UsageProvider) {
        self.refreshReadSuppressionLock.withLock {
            guard let token = self.refreshReadSuppressions.first(where: { $0.value.provider == provider })?.key
            else { return }
            self.refreshReadSuppressions[token]?.validatedNonpersistentSession = true
        }
    }

    public static func commitRefreshReadSuppression(
        _ gate: CookieRefreshReadSuppressionGate) -> CookieRefreshCommitSummary
    {
        let failed = CookieRefreshCommitSummary(stagedCount: 0, committedCount: 0, failedCount: 1)
        return self.withLegacyMutationLock("Cookie refresh commit lock failed", failure: failed) {
            guard let state = self.refreshReadSuppressionLock.withLock({
                self.refreshReadSuppressions.removeValue(forKey: gate.token)
            }) else {
                return failed
            }

            let stagedCount = state.stagedMutations.count
            guard stagedCount > 0 else {
                return CookieRefreshCommitSummary(
                    stagedCount: 0, committedCount: 0, failedCount: state.validatedNonpersistentSession ? 0 : 1)
            }
            guard stagedCount == 1,
                  let (key, mutation) = state.stagedMutations.first,
                  case let .store(entry, onCommit) = mutation
            else {
                return CookieRefreshCommitSummary(
                    stagedCount: stagedCount,
                    committedCount: 0,
                    failedCount: stagedCount)
            }
            guard KeychainCacheStore.storeResult(key: key, entry: entry) else {
                return CookieRefreshCommitSummary(stagedCount: 1, committedCount: 0, failedCount: 1)
            }
            self.updateDisplaySnapshot(key: key, entry: entry)
            if key == self.key(for: state.provider, scope: nil) {
                _ = self.removeLegacyEntry(for: state.provider)
            }
            onCommit?()
            return CookieRefreshCommitSummary(
                stagedCount: 1,
                committedCount: 1,
                failedCount: 0)
        }
    }

    public static func endRefreshReadSuppression(_ gate: CookieRefreshReadSuppressionGate) {
        _ = self.refreshReadSuppressionLock.withLock {
            self.refreshReadSuppressions.removeValue(forKey: gate.token)
        }
    }

    static func isRefreshReadSuppressed(provider: UsageProvider) -> Bool {
        self.refreshReadSuppressionLock.withLock {
            self.refreshReadSuppressions.values.contains { $0.provider == provider }
        }
    }

    private static func resolveRefreshRead(key: KeychainCacheStore.Key) -> CookieRefreshReadResolution {
        self.refreshReadSuppressionLock.withLock {
            guard let state = self.refreshReadSuppressions.values.first(where: {
                self.key(key, belongsTo: $0.provider)
            }) else { return .noGate }
            if case let .store(entry, _) = state.stagedMutations[key] { return .visible(entry) }
            return .visible(nil)
        }
    }

    private static func stageRefreshMutation(
        _ mutation: CookieRefreshStagedMutation,
        key: KeychainCacheStore.Key) -> Bool
    {
        self.refreshReadSuppressionLock.withLock {
            guard let token = self.refreshReadSuppressions.first(where: {
                self.key(key, belongsTo: $0.value.provider)
            })?.key else { return false }
            self.refreshReadSuppressions[token]?.stagedMutations[key] = mutation
            return true
        }
    }

    private static func key(_ key: KeychainCacheStore.Key, belongsTo provider: UsageProvider) -> Bool {
        key.category == "cookie" &&
            (key.identifier == provider.rawValue || key.identifier.hasPrefix("\(provider.rawValue)."))
    }

    /// Prevents conditional background refresh writes for the lifetime of an interactive credential mutation.
    /// Direct stores remain available to the interactive flow itself.
    public static func beginConditionalMutationGate(
        provider: UsageProvider,
        scope: Scope? = nil) -> ConditionalMutationGate
    {
        self.beginConditionalMutationGate(provider: provider, scope: scope, coordinator: .shared)
    }

    package static func beginConditionalMutationGate(
        provider: UsageProvider,
        scope: Scope? = nil,
        coordinator: ConditionalMutationCoordinator) -> ConditionalMutationGate
    {
        let key = self.key(for: provider, scope: scope)
        let token = UUID()
        coordinator.lock.withLock {
            var state = coordinator.gates[key] ?? ConditionalMutationGateState()
            state.generation &+= 1
            state.activeTokens.insert(token)
            coordinator.gates[key] = state
        }
        return ConditionalMutationGate(coordinator: coordinator, key: key, token: token)
    }

    public static func endConditionalMutationGate(_ gate: ConditionalMutationGate) {
        gate.coordinator.lock.withLock {
            guard var state = gate.coordinator.gates[gate.key],
                  state.activeTokens.remove(gate.token) != nil
            else { return }
            state.generation &+= 1
            gate.coordinator.gates[gate.key] = state
        }
    }

    /// Stores a replacement only when it can be normalized and durably written.
    /// Unlike ``store(provider:scope:cookieHeader:sourceLabel:now:)``, invalid input leaves the current entry intact.
    @discardableResult
    public static func storeResult(
        provider: UsageProvider,
        scope: Scope? = nil,
        cookieHeader: String,
        sourceLabel: String,
        authenticationFailurePolicy: CookieAuthenticationFailurePolicy? = nil,
        now: Date = Date()) -> Bool
    {
        guard let normalized = CookieHeaderNormalizer.normalize(cookieHeader) else { return false }
        let entry = Entry(
            cookieHeader: normalized,
            storedAt: now,
            sourceLabel: sourceLabel,
            authenticationFailurePolicy: authenticationFailurePolicy)
        return self.withLegacyMutationLock("Cookie cache observable store lock failed", failure: false) {
            self.storeLocked(entry: entry, provider: provider, scope: scope)
        }
    }

    enum ConditionalMutationObservation: Sendable {
        case authoritative(
            Entry?,
            gateGeneration: UInt64 = 0,
            coordinator: ConditionalMutationCoordinator = .shared)
        case keychainTemporarilyUnavailable(
            legacyEntry: Entry?,
            gateGeneration: UInt64 = 0,
            coordinator: ConditionalMutationCoordinator = .shared)

        var entry: Entry? {
            switch self {
            case let .authoritative(entry, _, _): entry
            case .keychainTemporarilyUnavailable: nil
            }
        }

        fileprivate var gateGeneration: UInt64 {
            switch self {
            case let .authoritative(_, gateGeneration, _),
                 let .keychainTemporarilyUnavailable(_, gateGeneration, _):
                gateGeneration
            }
        }

        fileprivate var coordinator: ConditionalMutationCoordinator {
            switch self {
            case let .authoritative(_, _, coordinator),
                 let .keychainTemporarilyUnavailable(_, _, coordinator):
                coordinator
            }
        }

        /// Updates the expected cache contents after this flow clears its observed entry without
        /// accepting interactive mutations that happened after the original observation.
        func afterOwnedClear() -> Self {
            .authoritative(
                nil,
                gateGeneration: self.gateGeneration,
                coordinator: self.coordinator)
        }
    }

    enum ConditionalMutationResult: Equatable, Sendable {
        case stored
        case rejected
        case storageUnavailable
    }

    private enum ConditionalObservationMatch {
        case matches
        case changed
        case storageUnavailable
    }

    /// Captures enough state to conditionally persist an asynchronous refresh after a transient
    /// Keychain read failure without mistaking an untouched legacy entry for a concurrent write.
    static func observeForConditionalMutation(
        provider: UsageProvider,
        scope: Scope? = nil,
        coordinator: ConditionalMutationCoordinator = .shared) -> ConditionalMutationObservation
    {
        coordinator.lock.withLock {
            let key = self.key(for: provider, scope: scope)
            let gateGeneration = coordinator.gates[key]?.generation ?? 0
            func observed(_ entry: Entry?) -> ConditionalMutationObservation {
                .authoritative(entry, gateGeneration: gateGeneration, coordinator: coordinator)
            }
            func unavailable(_ legacy: Entry?) -> ConditionalMutationObservation {
                .keychainTemporarilyUnavailable(
                    legacyEntry: legacy,
                    gateGeneration: gateGeneration,
                    coordinator: coordinator)
            }
            if case let .visible(visible) = self.resolveRefreshRead(key: key) {
                return observed(visible)
            }
            return self.withLegacyMutationLock("Cookie cache observation lock failed", failure: unavailable(nil)) {
                switch KeychainCacheStore.load(key: key, as: Entry.self) {
                case let .found(entry):
                    return observed(entry)
                case .interactionRequired, .temporarilyUnavailable:
                    return unavailable(scope == nil ? self.loadLegacyEntry(for: provider) : nil)
                case .invalid:
                    KeychainCacheStore.clear(key: key)
                case .missing:
                    break
                }
                return observed(scope == nil ? self.migrateLegacyEntryIfNeededLocked(provider: provider) : nil)
            }
        }
    }

    /// Stores against a state captured by `observeForConditionalMutation`. A transient initial
    /// Keychain failure may proceed only after Keychain recovers as missing and legacy state is unchanged.
    @discardableResult
    static func storeIfObservationCurrent(
        provider: UsageProvider,
        scope: Scope? = nil,
        expected: ConditionalMutationObservation,
        cookieHeader: String,
        sourceLabel: String,
        now: Date = Date()) -> Bool
    {
        self.storeIfObservationCurrentResult(
            provider: provider,
            scope: scope,
            expected: expected,
            cookieHeader: cookieHeader,
            sourceLabel: sourceLabel,
            now: now) == .stored
    }

    static func storeIfObservationCurrentResult(
        provider: UsageProvider,
        scope: Scope? = nil,
        expected: ConditionalMutationObservation,
        cookieHeader: String,
        sourceLabel: String,
        now: Date = Date()) -> ConditionalMutationResult
    {
        guard let normalized = CookieHeaderNormalizer.normalize(cookieHeader) else { return .rejected }
        let entry = Entry(cookieHeader: normalized, storedAt: now, sourceLabel: sourceLabel)
        return expected.coordinator.lock.withLock {
            let key = self.key(for: provider, scope: scope)
            let gateState = expected.coordinator.gates[key] ?? ConditionalMutationGateState()
            guard gateState.activeTokens.isEmpty,
                  gateState.generation == expected.gateGeneration
            else { return .rejected }
            return self.withLegacyMutationLock("Cookie cache observed store lock failed", failure: .rejected) {
                switch self.currentObservationMatch(expected, provider: provider, scope: scope) {
                case .changed:
                    return .rejected
                case .storageUnavailable:
                    return .storageUnavailable
                case .matches:
                    break
                }
                if self.storeLocked(entry: entry, provider: provider, scope: scope) { return .stored }
                switch KeychainCacheStore.load(key: key, as: Entry.self) {
                case .interactionRequired, .temporarilyUnavailable:
                    return .storageUnavailable
                case .found, .invalid, .missing:
                    break
                }
                return .rejected
            }
        }
    }

    private static func currentObservationMatch(
        _ expected: ConditionalMutationObservation,
        provider: UsageProvider,
        scope: Scope?) -> ConditionalObservationMatch
    {
        let key = self.key(for: provider, scope: scope)
        if case let .visible(visible) = self.resolveRefreshRead(key: key) {
            return visible == expected.entry ? .matches : .changed
        }
        switch KeychainCacheStore.load(key: key, as: Entry.self) {
        case let .found(current):
            guard case let .authoritative(entry, _, _) = expected else { return .changed }
            return current == entry ? .matches : .changed
        case .missing:
            let legacy = scope == nil ? self.loadLegacyEntry(for: provider) : nil
            switch expected {
            case let .authoritative(entry, _, _):
                return legacy == entry ? .matches : .changed
            case let .keychainTemporarilyUnavailable(previous, _, _):
                return scope != nil || legacy == previous ? .matches : .changed
            }
        case .interactionRequired, .temporarilyUnavailable:
            return .storageUnavailable
        case .invalid:
            return .changed
        }
    }

    private static func hasPinnedEntry(provider: UsageProvider, scope: Scope?) -> Bool {
        let key = self.key(for: provider, scope: scope)
        switch KeychainCacheStore.load(key: key, as: Entry.self) {
        case let .found(current):
            return current.authenticationFailurePolicy == .stopFallback
        case .interactionRequired, .temporarilyUnavailable:
            return true
        case .missing:
            return scope == nil
                && self.loadLegacyEntry(for: provider)?.authenticationFailurePolicy == .stopFallback
        case .invalid:
            return false
        }
    }
}
