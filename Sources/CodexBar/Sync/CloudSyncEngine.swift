import AppKit
import CloudKit
import CodexBarCore
import Foundation
import Observation
import Security

enum SyncAvailability: Equatable, Sendable {
    case available
    case missingEntitlement
    case noICloudAccount
    case restricted
}

struct SyncStatus: Equatable, Sendable {
    var needsAppUpdate = false
    var lastError: String?
    var lastSuccessfulFetchAt: Date?
    var lastSuccessfulPushAt: Date?
}

@MainActor
@Observable
final class CloudSyncState {
    var availability: SyncAvailability = .available
    var status = SyncStatus()
    var fleetDevices: [String: DeviceSyncPayload] = [:]
    var fleetSnapshots: [String: AccountSnapshotSyncPayload] = [:]
    var removeDeviceHandler: ((String) async -> Void)?
    @ObservationIgnored private var removingDevices: Set<String> = []

    func requestDeviceRemoval(_ deviceID: String) async {
        guard self.removingDevices.insert(deviceID).inserted else { return }
        defer { self.removingDevices.remove(deviceID) }
        await self.removeDeviceHandler?(deviceID)
    }

    func recordNames(removing deviceID: String, currentDeviceID: String) -> [String] {
        guard deviceID != currentDeviceID else { return [] }
        return self.fleetDevices.compactMap { $0.value.deviceID == deviceID ? $0.key : nil } +
            self.fleetSnapshots.compactMap { $0.value.deviceID == deviceID ? $0.key : nil }
    }

    func removeRecords(_ names: [String]) {
        for name in names {
            self.fleetDevices.removeValue(forKey: name)
            self.fleetSnapshots.removeValue(forKey: name)
        }
    }
}

struct CloudSyncQuotaRetryState: Equatable, Sendable {
    private(set) var baseDelay: TimeInterval?
    private(set) var failureCount = 0

    mutating func nextDelay(serverRetryAfter: TimeInterval?) -> TimeInterval {
        let base = self.baseDelay ?? max(serverRetryAfter ?? 60, 0)
        self.baseDelay = base
        let multiplier = pow(2, Double(self.failureCount))
        self.failureCount += 1
        return min(base * multiplier, 60 * 60)
    }

    mutating func reset() {
        self = Self()
    }
}

/// Runs CKSyncEngine delegate events serially without retaining the delegate callback's task context.
final class CloudSyncDelegateEventQueue: Sendable {
    typealias Operation = @Sendable () async -> Void

    private let continuation: AsyncStream<Operation>.Continuation
    private let worker: Task<Void, Never>

    init() {
        let (stream, continuation) = AsyncStream.makeStream(of: Operation.self)
        self.continuation = continuation
        self.worker = Task.detached(priority: .utility) {
            for await operation in stream {
                guard !Task.isCancelled else { return }
                await operation()
            }
        }
    }

    deinit {
        self.continuation.finish()
        self.worker.cancel()
    }

    func enqueue(_ operation: @escaping Operation) {
        self.continuation.yield(operation)
    }

    func drain() async {
        await withCheckedContinuation { continuation in
            self.enqueue { continuation.resume() }
        }
    }
}

enum CloudSyncBatchRecordProvider {
    static func record(
        for recordID: CKRecord.ID,
        desiredRecords: [CKRecord.ID: CKRecord],
        pendingSaveHashes: inout [String: String],
        removePendingChange: (CKSyncEngine.PendingRecordZoneChange) -> Void) -> CKRecord?
    {
        guard let record = desiredRecords[recordID] else {
            removePendingChange(.saveRecord(recordID))
            // Dropped saves receive no result callback to clear their in-flight marker.
            pendingSaveHashes.removeValue(forKey: recordID.recordName)
            return nil
        }
        return record
    }

    static func snapshot(_ record: CKRecord) throws -> AccountSnapshotSyncPayload? {
        guard let providerRaw = record["provider"] as? String,
              let provider = ProviderInstanceID(rawValue: providerRaw),
              let deviceID = record["deviceID"] as? String,
              let accountKey = record["accountKey"] as? String,
              let fetchedAt = record["fetchedAt"] as? Date,
              let displayLabel = record.encryptedValues["displayLabel"] as? String,
              let usagePayload = record.encryptedValues["usagePayload"] as? String
        else { return nil }
        let usage = try CanonicalSyncJSON.decode(UsageSnapshot.self, from: usagePayload)
        return AccountSnapshotSyncPayload(
            provider: provider,
            deviceID: deviceID,
            accountKey: accountKey,
            fetchedAt: fetchedAt,
            displayLabel: displayLabel,
            usage: usage,
            schemaVersion: (record["schemaVersion"] as? NSNumber)?.intValue ?? 0)
    }

    static func shouldApplySaveResult(_ record: CKRecord, pendingSaveHashes: [String: String]) -> Bool {
        guard record.recordType == SyncRecordType.accountSnapshot.rawValue else { return true }
        guard let payload = try? self.snapshot(record), let hash = try? CanonicalSyncJSON.hash(payload)
        else { return false }
        return pendingSaveHashes[record.recordID.recordName] == hash
    }
}

enum CloudSyncDirtyState {
    private static let providerIntentPrefix = "intent-"

    static func configurationRecordNamesToQueue(
        envelope: CloudSyncPersistence.Envelope,
        configuredProviders: [ProviderInstanceID]) -> Set<String>
    {
        var recordNames = Set(configuredProviders.compactMap { provider in
            envelope.dirtyProviders.contains(provider.rawValue)
                ? ProviderIntentPayload.recordName(for: provider)
                : nil
        })
        if envelope.preferencesDirty {
            recordNames.insert(PreferencesSyncPayload.recordName)
        }
        return recordNames
    }

    static func markBootstrapDirtyIfNeeded(
        configuredProviders: [ProviderInstanceID],
        envelope: inout CloudSyncPersistence.Envelope)
    {
        guard !envelope.recordMetadata.keys.contains(where: { $0.hasPrefix(self.providerIntentPrefix) }) else {
            return
        }
        envelope.dirtyProviders.formUnion(configuredProviders.map(\.rawValue))
        envelope.preferencesDirty = true
    }

    static func clearSavedRecords(
        _ recordNames: some Sequence<String>,
        envelope: inout CloudSyncPersistence.Envelope)
    {
        for recordName in recordNames {
            if recordName == PreferencesSyncPayload.recordName {
                envelope.preferencesDirty = false
            } else if recordName.hasPrefix(self.providerIntentPrefix) {
                envelope.dirtyProviders.remove(String(recordName.dropFirst(self.providerIntentPrefix.count)))
            }
        }
    }

    static func providerSyncContentChanged(
        from previous: ProviderConfig,
        previousSuppressedEnableIntents: Set<String>,
        to current: ProviderConfig,
        currentSuppressedEnableIntents: Set<String>) throws -> Bool
    {
        let previousPayload = CloudSyncEngine.providerIntentPayload(
            config: previous,
            suppressedEnableIntents: previousSuppressedEnableIntents)
        let currentPayload = CloudSyncEngine.providerIntentPayload(
            config: current,
            suppressedEnableIntents: currentSuppressedEnableIntents)
        guard try CanonicalSyncJSON.encode(previousPayload) == CanonicalSyncJSON.encode(currentPayload) else {
            return true
        }
        let previousSecrets = try ProviderIntentPayload.secretFields(for: previous, includeSecrets: true)
        let currentSecrets = try ProviderIntentPayload.secretFields(for: current, includeSecrets: true)
        return previousSecrets != currentSecrets
    }
}

enum CloudSyncSnapshotMigration {
    static func obsoleteRecordNames(
        liveSnapshots: [AccountSnapshotSyncPayload],
        hashes: [String: String],
        envelope: CloudSyncPersistence.Envelope) -> Set<String>
    {
        AccountSnapshotSyncPayload.obsoleteEmailKeyedRecordNames(
            liveSnapshots: liveSnapshots,
            knownRecordNames: Set(hashes.keys).union(envelope.fleetSnapshots.keys))
    }

    static func drop(
        _ names: Set<String>,
        hashes: inout [String: String],
        envelope: inout CloudSyncPersistence.Envelope,
        desiredRecords: inout [CKRecord.ID: CKRecord],
        zoneID: CKRecordZone.ID) -> [CKRecord.ID]
    {
        names.map { name in
            let recordID = CKRecord.ID(recordName: name, zoneID: zoneID)
            desiredRecords.removeValue(forKey: recordID)
            hashes.removeValue(forKey: name)
            envelope.fleetSnapshots.removeValue(forKey: name)
            envelope.encodedSystemFields.removeValue(forKey: name)
            envelope.recordMetadata.removeValue(forKey: name)
            return recordID
        }
    }

    static func predecessorNames(
        for snapshot: AccountSnapshotSyncPayload,
        obsoleteNames: Set<String>) -> Set<String>
    {
        guard let predecessor = snapshot.emailKeyedPredecessorRecordName(),
              obsoleteNames.contains(predecessor)
        else {
            return []
        }
        return [predecessor]
    }

    static func takeDeletes(
        forSavedRecordNames savedNames: [String],
        pending: inout [String: Set<String>],
        afterLiveSnapshotReconciliation hasReconciledLiveSnapshots: Bool = true) -> Set<String>
    {
        guard hasReconciledLiveSnapshots else { return [] }
        var toDrop: Set<String> = []
        for name in savedNames {
            if let obsolete = pending.removeValue(forKey: name) {
                toDrop.formUnion(obsolete)
            }
        }
        return toDrop.subtracting(pending.values.joined())
    }

    static func retainingObsoletePredecessors(
        in pending: inout [String: Set<String>],
        obsoleteNames: Set<String>)
    {
        pending = pending.compactMapValues { predecessors in
            let live = predecessors.intersection(obsoleteNames)
            return live.isEmpty ? nil : live
        }
    }

    static func assigningPredecessors(
        _ predecessors: Set<String>,
        to replacement: String,
        pending: inout [String: Set<String>])
    {
        pending[replacement] = predecessors.isEmpty ? nil : predecessors
    }

    static func cancelledPersistedDeletes(
        pendingDeletes: Set<String>,
        liveNames: Set<String>) -> Set<String>
    {
        pendingDeletes.intersection(liveNames)
    }

    static func pendingDeletesToRequeue(
        pendingDeletes: Set<String>,
        liveNames: Set<String>) -> Set<String>
    {
        pendingDeletes.subtracting(liveNames)
    }

    static func liveSnapshotRecordNames(
        pendingRecordNames: some Sequence<String>,
        storedRecordNames: some Sequence<String>) -> Set<String>
    {
        Set(pendingRecordNames).union(storedRecordNames)
    }

    static func retryableFailedDeletes(
        _ failures: [CKRecord.ID: CKError],
        liveNames: Set<String> = []) -> [CKRecord.ID]
    {
        failures.compactMap { recordID, error in
            guard self.retryDelay(for: error) != nil, !liveNames.contains(recordID.recordName) else { return nil }
            return recordID
        }
    }

    static func reportableFailedDeletes(_ failures: [CKRecord.ID: CKError]) -> [CKError] {
        failures.values.filter { error in
            error.code != .unknownItem && self.retryDelay(for: error) == nil
        }
    }

    /// Delayed retries only for recoverable CloudKit failures. Terminal per-record errors such as
    /// `permissionFailure`, `notAuthenticated`, and `invalidArguments` are reported once.
    static func retryDelay(for error: CKError) -> TimeInterval? {
        switch error.code {
        case .unknownItem, .permissionFailure, .notAuthenticated, .invalidArguments:
            return nil
        case .networkUnavailable, .networkFailure, .serviceUnavailable, .requestRateLimited, .zoneBusy, .quotaExceeded,
             .serverResponseLost, .accountTemporarilyUnavailable:
            return max(error.retryAfterSeconds ?? 1, 1)
        default:
            guard let retryAfter = error.retryAfterSeconds else { return nil }
            return max(retryAfter, 1)
        }
    }

    static func finishedFailedDeleteNames(_ failures: [CKRecord.ID: CKError]) -> Set<String> {
        Set(failures.compactMap { recordID, error in
            self.retryDelay(for: error) == nil ? recordID.recordName : nil
        })
    }

    static func abandonedReplacementNames(
        failures: [String: CKError],
        pendingReplacements: Set<String>) -> Set<String>
    {
        Set(failures.compactMap { name, error in
            pendingReplacements.contains(name) && self.retryDelay(for: error) == nil ? name : nil
        })
    }

    static func applyConfirmedSaveHashes(
        savedRecordNames: [String],
        pendingSaveHashes: inout [String: String],
        lastSnapshotHashes: inout [String: String])
    {
        for name in savedRecordNames {
            guard let hash = pendingSaveHashes.removeValue(forKey: name) else { continue }
            lastSnapshotHashes[name] = hash
        }
    }

    static func applyTerminalSaveSkip(
        recordName: String,
        error: CKError,
        pendingSaveHashes: inout [String: String],
        skippedTerminalReplacementHashes: inout [String: String])
    {
        guard self.retryDelay(for: error) == nil,
              let hash = pendingSaveHashes.removeValue(forKey: recordName) else { return }
        skippedTerminalReplacementHashes[recordName] = hash
    }

    static func mergingPendingSnapshots(
        _ pending: [AccountSnapshotSyncPayload],
        with extras: [AccountSnapshotSyncPayload]) -> [AccountSnapshotSyncPayload]
    {
        guard !extras.isEmpty else { return pending }
        var names = Set(pending.lazy.map(\.recordName))
        return pending + extras.filter { names.insert($0.recordName).inserted }
    }

    static func unpublishedFleetSnapshots(
        savedRecordNames: [String],
        fleetSnapshots: [String: AccountSnapshotSyncPayload],
        lastSnapshotHashes: [String: String]) -> [AccountSnapshotSyncPayload]
    {
        savedRecordNames.compactMap { name in
            guard let payload = fleetSnapshots[name],
                  let hash = try? CanonicalSyncJSON.hash(payload),
                  lastSnapshotHashes[name] != hash
            else { return nil }
            return payload
        }
    }
}

enum CloudSyncLifecycle {
    static func isCurrentEngine(
        originatingEngine: ObjectIdentifier?,
        currentEngine: ObjectIdentifier?) -> Bool
    {
        guard let originatingEngine, let currentEngine else { return false }
        return originatingEngine == currentEngine
    }
}

enum CloudSyncEntitlementGate {
    static let entitlement = "com.apple.developer.icloud-services"

    private static func entitlementValue(_ name: String) -> Any? {
        guard let task = SecTaskCreateFromSelf(nil) else { return nil }
        return SecTaskCopyValueForEntitlement(task, name as CFString, nil)
    }

    static func hasICloudServicesEntitlement() -> Bool {
        (self.entitlementValue(self.entitlement) as? [String])?.contains("CloudKit") == true
    }

    @MainActor
    static func prepareForSync(
        enabled: Bool,
        entitlementValue: (String) -> Any? = Self.entitlementValue,
        register: () -> Void = { NSApplication.shared.registerForRemoteNotifications() }) -> Bool
    {
        guard enabled, (entitlementValue(self.entitlement) as? [String])?.contains("CloudKit") == true else {
            return false
        }
        if let environment = entitlementValue("com.apple.developer.aps-environment") as? String,
           ["development", "production"].contains(environment)
        {
            register()
        }
        return true
    }
}

@MainActor
final class CloudSyncEngine: CKSyncEngineDelegate {
    nonisolated static let containerIdentifier = "iCloud.com.steipete.codexbar"
    nonisolated static let zoneID = CKRecordZone.ID(zoneName: "CodexBarSync", ownerName: CKCurrentUserDefaultName)

    private let settings: SettingsStore
    private let state: CloudSyncState
    private let persistence: CloudSyncPersistence
    private nonisolated let delegateEventQueue = CloudSyncDelegateEventQueue()
    // Fetched record metadata can still need saving when no provider or preference is dirty.
    private var envelopeNeedsSave = false
    private var persistenceEnvelope: CloudSyncPersistence.Envelope {
        didSet { self.envelopeNeedsSave = true }
    }

    private var engine: CKSyncEngine?
    private var desiredRecords: [CKRecord.ID: CKRecord] = [:]
    private var enabled = false
    private var configPushTask: Task<Void, Never>?
    private var snapshotPushTask: Task<Void, Never>?
    private var periodicFetchTask: Task<Void, Never>?
    private var lastSnapshotPushAt: Date?
    private var pendingSnapshots: [AccountSnapshotSyncPayload] = []
    private var lastSnapshotHashes: [String: String] = [:]
    private var skippedTerminalReplacementHashes: [String: String] = [:]
    private var pendingSaveHashes: [String: String] = [:]
    private var lastKnownProviderConfigs: [ProviderInstanceID: ProviderConfig] = [:]
    private var lastKnownPreferences: SyncedPreferences?
    private var lastKnownIncludeSecrets: Bool?
    private var quotaRetryState = CloudSyncQuotaRetryState()
    private var didRehydrateFleetState = false
    /// Restored predecessor mappings must not delete until local live snapshots have been applied.
    private var hasReconciledLiveSnapshots = false
    private var applyGeneration = 0
    private let beforeApply: (@Sendable () async -> Void)?
    private let logger = CodexBarLog.logger(LogCategories.settings)

    init(
        settings: SettingsStore,
        state: CloudSyncState,
        persistence: CloudSyncPersistence = CloudSyncPersistence(),
        initialConfiguration: CodexBarConfig? = nil,
        initialPreferences: SyncedPreferences? = nil,
        initialIncludeSecrets: Bool? = nil,
        beforeApply: (@Sendable () async -> Void)? = nil)
    {
        self.settings = settings
        self.state = state
        self.persistence = persistence
        self.persistenceEnvelope = persistence.load()
        if let initialConfiguration {
            self.lastKnownProviderConfigs = Dictionary(
                uniqueKeysWithValues: initialConfiguration.providers.map { ($0.id, $0) })
        }
        self.lastKnownPreferences = initialPreferences
        self.lastKnownIncludeSecrets = initialIncludeSecrets
        self.beforeApply = beforeApply
    }

    func start(enabled: Bool) async {
        guard CloudSyncEntitlementGate.hasICloudServicesEntitlement() else {
            self.state.availability = .missingEntitlement
            return
        }
        self.state.availability = .available
        guard enabled else { return }
        await self.setEnabled(true)
    }

    func setEnabled(_ enabled: Bool) async {
        self.enabled = enabled
        guard enabled else {
            await self.stopEngine(clearPersistence: false)
            return
        }
        guard CloudSyncEntitlementGate.hasICloudServicesEntitlement() else {
            self.state.availability = .missingEntitlement
            return
        }
        do {
            let initialized = try await self.initializeEngineIfNeeded()
            guard self.engine != nil else { return }
            // First sync on this device: apply the fleet's existing state before composing
            // any push. Otherwise a fresh device's records (editCount 1, newer timestamps)
            // win conflict ties against the fleet's records and clobber them server-side.
            if !self.persistenceEnvelope.recordMetadata.keys.contains(where: { $0.hasPrefix("intent-") }) {
                await self.fetchChanges()
            }
            let configuredProviders = self.settings.configSnapshot.providers.map(\.id)
            CloudSyncDirtyState.markBootstrapDirtyIfNeeded(
                configuredProviders: configuredProviders,
                envelope: &self.persistenceEnvelope)
            self.persistEnvelope()
            try self.queueCurrentConfigurationAndPreferences()
            guard !self.state.status.needsAppUpdate else { return }
            self.queueDeviceRecord()
            self.startPeriodicFetchTimer()
            self.scheduleFetchChanges(scopedToSyncZone: !initialized)
        } catch {
            self.record(error: error)
        }
    }

    func resumeOrFetch(enabled: Bool) async {
        guard enabled else { return }
        if self.engine == nil {
            await self.start(enabled: true)
        } else {
            await self.fetchChanges()
        }
    }

    func localUserConfigurationDidChange(_ config: CodexBarConfig) {
        let previousSuppressedEnableIntents = self.persistenceEnvelope.suppressedEnableIntents
        for providerConfig in config.providers {
            guard let previous = self.lastKnownProviderConfigs[providerConfig.id] else {
                self.persistenceEnvelope.dirtyProviders.insert(providerConfig.id.rawValue)
                continue
            }
            if previous.enabled != providerConfig.enabled {
                self.persistenceEnvelope.suppressedEnableIntents.remove(providerConfig.id.rawValue)
            }
            do {
                guard try CloudSyncDirtyState.providerSyncContentChanged(
                    from: previous,
                    previousSuppressedEnableIntents: previousSuppressedEnableIntents,
                    to: providerConfig,
                    currentSuppressedEnableIntents: self.persistenceEnvelope.suppressedEnableIntents)
                else { continue }
            } catch {
                self.logger.error("Failed to compare provider sync content: \(error)")
            }
            self.persistenceEnvelope.dirtyProviders.insert(providerConfig.id.rawValue)
        }
        self.lastKnownProviderConfigs = Dictionary(uniqueKeysWithValues: config.providers.map { ($0.id, $0) })
        if self.envelopeNeedsSave { self.persistEnvelope() }
    }

    func localUserPreferencesDidChange(_ preferences: SyncedPreferences) {
        defer { self.lastKnownPreferences = preferences }
        guard let previous = self.lastKnownPreferences else { return }
        do {
            guard try CanonicalSyncJSON.encode(previous) != CanonicalSyncJSON.encode(preferences) else { return }
        } catch {
            self.logger.error("Failed to compare synced preferences: \(error)")
        }
        self.persistenceEnvelope.preferencesDirty = true
        self.persistEnvelope()
    }

    func localIncludeSecretsDidChange(_ includeSecrets: Bool, config: CodexBarConfig) {
        defer { self.lastKnownIncludeSecrets = includeSecrets }
        guard let previous = self.lastKnownIncludeSecrets, previous != includeSecrets else { return }
        self.persistenceEnvelope.dirtyProviders.formUnion(config.providers.map(\.id.rawValue))
        self.persistEnvelope()
    }

    func scheduleConfigurationPush() {
        guard self.enabled, self.engine != nil else { return }
        self.configPushTask?.cancel()
        self.configPushTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                try self?.queueCurrentConfigurationAndPreferences()
            } catch is CancellationError {
                return
            } catch {
                self?.record(error: error)
            }
        }
    }

    func queueSnapshots(_ snapshots: [AccountSnapshotSyncPayload]) async {
        guard self.enabled, self.engine != nil else { return }
        let options = (
            enabled: self.settings.iCloudSyncSnapshotsEnabled,
            lowPower: self.settings.backgroundWorkLowPowerModeEnabled || ProcessInfo.processInfo.isLowPowerModeEnabled,
            needsAppUpdate: self.state.status.needsAppUpdate)
        guard options.enabled, !options.lowPower, !options.needsAppUpdate else { return }
        self.pendingSnapshots = snapshots
        let elapsed = self.lastSnapshotPushAt.map { Date().timeIntervalSince($0) } ?? .infinity
        if elapsed >= 120 {
            self.pushPendingSnapshots()
            return
        }
        self.snapshotPushTask?.cancel()
        self.snapshotPushTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(120 - elapsed))
                guard !Task.isCancelled else { return }
                self?.pushPendingSnapshots()
            } catch {
                return
            }
        }
    }

    func fetchChanges(scopedToSyncZone: Bool = true) async {
        guard self.enabled, let engine = self.engine else { return }
        do {
            try await engine.fetchChanges(.init(scope: scopedToSyncZone ? .zoneIDs([Self.zoneID]) : .all))
            self.state.status.lastSuccessfulFetchAt = Date()
        } catch {
            self.record(error: error)
        }
    }

    func stop() async {
        await self.setEnabled(false)
    }

    private func initializeEngineIfNeeded() async throws -> Bool {
        guard self.engine == nil else { return false }
        // This is the first CKContainer access, and every path here has already passed the entitlement gate.
        let container = CKContainer(identifier: Self.containerIdentifier)
        let accountStatus = try await container.accountStatus()
        switch accountStatus {
        case .available:
            self.state.availability = .available
        case .restricted:
            self.state.availability = .restricted
            return false
        case .noAccount, .couldNotDetermine, .temporarilyUnavailable:
            self.state.availability = .noICloudAccount
            return false
        @unknown default:
            self.state.availability = .noICloudAccount
            return false
        }

        guard CloudSyncEntitlementGate.prepareForSync(enabled: self.settings.iCloudSyncEnabled),
              self.enabled, self.engine == nil else { return false }
        let configuration = CKSyncEngine.Configuration(
            database: container.privateCloudDatabase,
            stateSerialization: self.persistenceEnvelope.stateSerialization,
            delegate: self)
        let engine = CKSyncEngine(configuration)
        self.engine = engine
        self.rehydrateFleetStateIfNeeded()
        engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
        return true
    }

    private func queueCurrentConfigurationAndPreferences() throws {
        guard let engine = self.engine else { return }
        if self.persistenceEnvelope.recordMetadata.values.contains(where: {
            ($0.schemaVersion ?? 0) > CodexBarSyncSchema.currentVersion
        }) {
            self.state.status.needsAppUpdate = true
            return
        }
        let snapshot = (
            config: self.settings.configSnapshot,
            includeSecrets: self.settings.iCloudSyncIncludeSecrets,
            preferences: self.settings.syncedPreferences)
        for config in snapshot.config.providers where self.lastKnownProviderConfigs[config.id] == nil {
            self.lastKnownProviderConfigs[config.id] = config
        }
        if self.lastKnownPreferences == nil {
            self.lastKnownPreferences = snapshot.preferences
        }
        if self.lastKnownIncludeSecrets == nil {
            self.lastKnownIncludeSecrets = snapshot.includeSecrets
        }
        let recordNames = CloudSyncDirtyState.configurationRecordNamesToQueue(
            envelope: self.persistenceEnvelope,
            configuredProviders: snapshot.config.providers.map(\.id))
        for config in snapshot.config.providers
            where recordNames.contains(ProviderIntentPayload.recordName(for: config.id))
        {
            try self.queueProviderIntent(config, includeSecrets: snapshot.includeSecrets, engine: engine)
        }
        if recordNames.contains(PreferencesSyncPayload.recordName) {
            try self.queuePreferences(snapshot.preferences, engine: engine)
        }
    }

    private func queueProviderIntent(
        _ config: ProviderConfig,
        includeSecrets: Bool,
        engine: CKSyncEngine) throws
    {
        guard let record = try self.preparedProviderIntentRecord(for: config, includeSecrets: includeSecrets) else {
            return
        }
        self.desiredRecords[record.recordID] = record
        engine.state.add(pendingRecordZoneChanges: [.saveRecord(record.recordID)])
    }

    func preparedProviderIntentRecord(
        for config: ProviderConfig,
        includeSecrets: Bool) throws -> CKRecord?
    {
        let intent = Self.providerIntentPayload(
            config: config,
            suppressedEnableIntents: self.persistenceEnvelope.suppressedEnableIntents)
        let payload = try CanonicalSyncJSON.string(intent)
        let recordID = self.recordID(named: ProviderIntentPayload.recordName(for: config.id))
        let record = self.record(type: .providerIntent, id: recordID)
        let persistedSecretKeys = self.persistenceEnvelope.recordMetadata[recordID.recordName]?
            .uploadedSecretFields ?? []
        let existingSecretKeys = Set(record.encryptedValues.allKeys()).union(persistedSecretKeys)
        let secretFields = try ProviderIntentPayload.secretFields(
            for: config,
            includeSecrets: includeSecrets,
            previouslyUploadedFields: existingSecretKeys)
        let unchanged = (record["payload"] as? String) == payload
            && self.encryptedStringFields(record) == secretFields
        guard !unchanged else { return nil }

        record["schemaVersion"] = CodexBarSyncSchema.currentVersion as CKRecordValue
        record["provider"] = config.id.rawValue as CKRecordValue
        record["payload"] = payload as CKRecordValue
        record["editCount"] = (self.editCount(record) + 1) as CKRecordValue
        record["modifiedAt"] = Date() as CKRecordValue
        for field in ProviderIntentSecretField.allCases {
            record.encryptedValues[field.rawValue] = nil
        }
        for (key, value) in secretFields {
            record.encryptedValues[key] = value as CKRecordValue
        }
        return record
    }

    nonisolated static func providerIntentPayload(
        config: ProviderConfig,
        suppressedEnableIntents: Set<String>) -> ProviderIntentPayload
    {
        var payload = ProviderIntentPayload(config: config)
        if suppressedEnableIntents.contains(config.id.rawValue), config.enabled != true {
            payload.enabled = true
        }
        return payload
    }

    private func queuePreferences(_ preferences: SyncedPreferences, engine: CKSyncEngine) throws {
        let payload = try CanonicalSyncJSON.string(PreferencesSyncPayload(preferences: preferences))
        let recordID = self.recordID(named: PreferencesSyncPayload.recordName)
        let record = self.record(type: .preferences, id: recordID)
        guard (record["payload"] as? String) != payload else { return }
        record["schemaVersion"] = CodexBarSyncSchema.currentVersion as CKRecordValue
        record["payload"] = payload as CKRecordValue
        record["editCount"] = (self.editCount(record) + 1) as CKRecordValue
        record["modifiedAt"] = Date() as CKRecordValue
        self.desiredRecords[recordID] = record
        engine.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])
    }

    private func queueDeviceRecord() {
        guard let engine = self.engine else { return }
        let deviceID = self.settings.iCloudSyncDeviceID
        let payload = DeviceSyncPayload(
            deviceID: deviceID,
            hostName: ProcessInfo.processInfo.hostName,
            model: Self.deviceModel(),
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
            lastSeen: Date())
        let recordID = self.recordID(named: payload.recordName)
        let record = self.record(type: .device, id: recordID)
        record["schemaVersion"] = payload.schemaVersion as CKRecordValue
        record["deviceID"] = payload.deviceID as CKRecordValue
        record["hostName"] = payload.hostName as CKRecordValue
        record["model"] = payload.model as CKRecordValue
        record["appVersion"] = payload.appVersion as CKRecordValue
        record["lastSeen"] = payload.lastSeen as CKRecordValue
        self.desiredRecords[recordID] = record
        engine.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])
        self.persistenceEnvelope.fleetDevices[payload.recordName] = payload
        self.state.fleetDevices[payload.recordName] = payload
        self.persistEnvelope()
    }

    // MARK: CKSyncEngineDelegate

    nonisolated func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        self.delegateEventQueue.enqueue { [weak self] in
            await self?.processEvent(event, syncEngine: syncEngine)
        }
    }

    private func processEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        // Retired records and their fetch checkpoint must be discarded together.
        guard self.enabled, self.engine === syncEngine, !Task.isCancelled else { return }
        switch event {
        case let .stateUpdate(update):
            self.persistenceEnvelope.stateSerialization = update.stateSerialization
            self.persistEnvelope()
        case let .accountChange(change):
            switch change.changeType {
            case .signOut, .switchAccounts:
                await self.stopEngine(clearPersistence: true)
            case .signIn:
                break
            @unknown default:
                await self.stopEngine(clearPersistence: true)
            }
        case let .fetchedRecordZoneChanges(changes):
            await self.applyFetchedRecords(changes.modifications.map(\.record))
            guard self.engine === syncEngine, !Task.isCancelled else { return }
            self.applyDeletedRecords(changes.deletions.map(\.recordID.recordName))
            self.state.status.lastSuccessfulFetchAt = Date()
        case let .sentRecordZoneChanges(changes):
            if !changes.savedRecords.isEmpty || !changes.deletedRecordIDs.isEmpty {
                self.quotaRetryState.reset()
            }
            let savedNames = changes.savedRecords.compactMap { record -> String? in
                guard CloudSyncBatchRecordProvider.shouldApplySaveResult(
                    record,
                    pendingSaveHashes: self.pendingSaveHashes)
                else {
                    if let desired = self.desiredRecords[record.recordID] {
                        self.cacheSystemFields(record)
                        self.desiredRecords[record.recordID] = Self.copyUserFields(from: desired, onto: record)
                    }
                    return nil
                }
                let uploadedSecrets: Set<String>? = if record.recordType == SyncRecordType.providerIntent.rawValue {
                    CloudSyncPersistence.nonEmptyEncryptedSecretFieldNames(in: record)
                        ?? self.desiredRecords[record.recordID]
                        .flatMap(CloudSyncPersistence.nonEmptyEncryptedSecretFieldNames)
                        ?? []
                } else {
                    nil
                }
                self.cacheSystemFields(record, uploadedSecretFields: uploadedSecrets)
                self.desiredRecords.removeValue(forKey: record.recordID)
                return record.recordID.recordName
            }
            CloudSyncDirtyState.clearSavedRecords(savedNames, envelope: &self.persistenceEnvelope)
            // Evaluate confirmed saves before abandoning terminal failures so a mixed batch
            // still counts a failed sibling's shared predecessor as referenced.
            self.finishConfirmedSnapshotMigrations(savedRecordNames: savedNames, syncEngine: syncEngine)
            for failure in changes.failedRecordSaves where CloudSyncBatchRecordProvider.shouldApplySaveResult(
                failure.record, pendingSaveHashes: self.pendingSaveHashes)
            {
                await self.handleSaveFailure(failure.record, error: failure.error, syncEngine: syncEngine)
            }
            self.handleSentRecordDeletes(
                deletedIDs: changes.deletedRecordIDs,
                failures: changes.failedRecordDeletes)
            self.persistEnvelope()
            if !changes.savedRecords.isEmpty {
                self.state.status.lastSuccessfulPushAt = Date()
            }
            if !self.pendingSnapshots.isEmpty {
                Task { [weak self] in
                    self?.pushPendingSnapshots()
                }
            }
        case let .fetchedDatabaseChanges(changes):
            if changes.deletions.contains(where: { $0.zoneID == Self.zoneID }) {
                syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
            }
        default:
            break
        }
    }

    nonisolated func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch?
    {
        await self.makeChangeBatch(context, syncEngine: syncEngine)
    }

    private func makeChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch?
    {
        guard self.enabled, self.engine === syncEngine else { return nil }
        let changes = syncEngine.state.pendingRecordZoneChanges.filter(context.options.scope.contains)
        let batch = await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: changes) { [weak self] recordID in
            await self?.recordForPendingSave(recordID, syncEngine: syncEngine)
        }
        return self.enabled && self.engine === syncEngine ? batch : nil
    }

    func recordForPendingSave(_ recordID: CKRecord.ID, syncEngine: CKSyncEngine? = nil) -> CKRecord? {
        guard syncEngine == nil || (self.enabled && self.engine === syncEngine) else { return nil }
        return CloudSyncBatchRecordProvider.record(
            for: recordID, desiredRecords: self.desiredRecords, pendingSaveHashes: &self.pendingSaveHashes)
        { change in
            syncEngine?.state.remove(pendingRecordZoneChanges: [change])
        }
    }

    func applyFetchedRecords(_ records: [CKRecord]) async {
        guard !Task.isCancelled else { return }
        self.applyGeneration &+= 1
        let generation = self.applyGeneration
        guard await self.applyIfCurrent(generation, body: {
            if records.contains(where: { self.schemaVersion($0) > CodexBarSyncSchema.currentVersion }) {
                self.state.status.needsAppUpdate = true
                records.forEach(self.cacheSystemFields)
                return false
            }
            return true
        }) == true else { return }

        for record in records {
            do {
                guard try await self.applyIfCurrent(generation, body: {
                    self.cacheSystemFields(record)
                    guard self.shouldApplyServerRecord(record) else { return }
                    switch record.recordType {
                    case SyncRecordType.providerIntent.rawValue:
                        try self.applyProviderIntent(record)
                    case SyncRecordType.preferences.rawValue:
                        try self.applyPreferences(record)
                    case SyncRecordType.device.rawValue:
                        self.applyDevice(record)
                    case SyncRecordType.accountSnapshot.rawValue:
                        try self.applyAccountSnapshot(record)
                    default:
                        break
                    }
                }) != nil else { return }
            } catch {
                self.record(error: error)
            }
        }
    }

    /// Validate after suspension, then commit settings and bookkeeping without another actor hop.
    private func applyIfCurrent<Value>(_ generation: Int, body: () throws -> Value) async rethrows -> Value? {
        await self.beforeApply?()
        guard !Task.isCancelled, generation == self.applyGeneration,
              !self.state.status.needsAppUpdate else { return nil }
        return try body()
    }

    private func shouldApplyServerRecord(_ server: CKRecord) -> Bool {
        guard let engine = self.engine,
              engine.state.pendingRecordZoneChanges.contains(.saveRecord(server.recordID)),
              let local = self.desiredRecords[server.recordID],
              server.recordType == SyncRecordType.providerIntent.rawValue
              || server.recordType == SyncRecordType.preferences.rawValue
        else {
            return true
        }
        guard self.localWinsConflict(local, server: server) else {
            engine.state.remove(pendingRecordZoneChanges: [.saveRecord(server.recordID)])
            self.desiredRecords.removeValue(forKey: server.recordID)
            return true
        }
        let rebased = Self.copyUserFields(from: local, onto: server)
        self.desiredRecords[server.recordID] = rebased
        engine.state.add(pendingRecordZoneChanges: [.saveRecord(server.recordID)])
        return false
    }

    private func applyProviderIntent(_ record: CKRecord) throws {
        guard let payloadString = record["payload"] as? String else { return }
        let payload = try CanonicalSyncJSON.decode(ProviderIntentPayload.self, from: payloadString)
        let secrets = self.encryptedStringFields(record)
        var config = self.settings.configSnapshot
        guard let local = config.providerConfig(for: payload.provider) else { return }
        let merged = try payload.applying(
            to: local,
            secretFields: self.settings.iCloudSyncIncludeSecrets ? secrets : [:],
            canEnable: self.settings.canEnableProviderFromSync)
        config.setProviderConfig(merged)
        self.settings.applyExternalConfig(config, reason: "icloud", affectsBackgroundWork: true)
        // applyExternalConfig deliberately skips persistence (its other caller reloads FROM
        // the config file). Sync applies originate remotely, so the merge must reach disk —
        // the CLI and the next app launch read config.json, not our in-memory state.
        self.settings.schedulePersistConfig()
        self.lastKnownProviderConfigs[payload.provider] = merged
        if payload.enabled == true, merged.enabled != true {
            self.persistenceEnvelope.suppressedEnableIntents.insert(payload.provider.rawValue)
        } else {
            self.persistenceEnvelope.suppressedEnableIntents.remove(payload.provider.rawValue)
        }
        self.persistEnvelope()
    }

    private func applyPreferences(_ record: CKRecord) throws {
        guard let payloadString = record["payload"] as? String else { return }
        let payload = try CanonicalSyncJSON.decode(PreferencesSyncPayload.self, from: payloadString)
        self.lastKnownPreferences = payload.preferences
        self.settings.applySyncedPreferences(payload.preferences)
    }

    private func applyDevice(_ record: CKRecord) {
        guard let deviceID = record["deviceID"] as? String,
              let hostName = record["hostName"] as? String,
              let model = record["model"] as? String,
              let appVersion = record["appVersion"] as? String,
              let lastSeen = record["lastSeen"] as? Date
        else { return }
        let payload = DeviceSyncPayload(
            deviceID: deviceID,
            hostName: hostName,
            model: model,
            appVersion: appVersion,
            lastSeen: lastSeen,
            schemaVersion: self.schemaVersion(record))
        self.persistenceEnvelope.fleetDevices[record.recordID.recordName] = payload
        self.state.fleetDevices[record.recordID.recordName] = payload
    }

    private func applyAccountSnapshot(_ record: CKRecord) throws {
        guard self.pendingSaveHashes[record.recordID.recordName] == nil,
              let payload = try CloudSyncBatchRecordProvider.snapshot(record)
        else { return }
        self.persistenceEnvelope.fleetSnapshots[record.recordID.recordName] = payload
        self.state.fleetSnapshots[record.recordID.recordName] = payload
    }

    func handleSaveFailure(
        _ record: CKRecord,
        error: CKError,
        syncEngine: CKSyncEngine? = nil) async
    {
        guard syncEngine == nil || (self.enabled && self.engine === syncEngine) else { return }
        switch error.code {
        case .quotaExceeded:
            let retry = self.quotaRetryState.nextDelay(serverRetryAfter: error.retryAfterSeconds)
            self.scheduleRetry(recordID: record.recordID, after: retry)
        case .accountTemporarilyUnavailable:
            let retry = CloudSyncSnapshotMigration.retryDelay(for: error) ?? 1
            self.scheduleRetry(recordID: record.recordID, after: retry)
        case .serverRecordChanged:
            guard let server = error.serverRecord else {
                self.record(error: error)
                self.pendingSaveHashes.removeValue(forKey: record.recordID.recordName)
                return
            }
            if let syncEngine { await self.resolveConflict(with: server, syncEngine: syncEngine) }
        case .unknownItem where record.recordChangeTag != nil
            || self.persistenceEnvelope.encodedSystemFields[record.recordID.recordName] != nil:
            await self.applyIfCurrent(self.applyGeneration) {
                let name = record.recordID.recordName
                self.persistenceEnvelope.encodedSystemFields.removeValue(forKey: name)
                self.persistenceEnvelope.recordMetadata.removeValue(forKey: name)
                self.lastSnapshotHashes.removeValue(forKey: name)
                self.skippedTerminalReplacementHashes.removeValue(forKey: name)
                // Rebuild the prepared record too; clearing the persisted change tag alone cannot heal this save.
                let desired = self.desiredRecords[record.recordID] ?? record
                self.desiredRecords[record.recordID] = Self.copyUserFields(
                    from: desired, onto: CKRecord(recordType: desired.recordType, recordID: record.recordID))
                self.persistEnvelope()
                syncEngine?.state.add(pendingRecordZoneChanges: [.saveRecord(record.recordID)])
            }
        case .zoneNotFound:
            self.recreateZoneAndRequeue(record, syncEngine: syncEngine)
        default:
            let resetEncryptedData = (error.userInfo[CKErrorUserDidResetEncryptedDataKey] as? NSNumber)?
                .boolValue == true
            if resetEncryptedData {
                self.recreateZoneAndRequeue(record, syncEngine: syncEngine)
            } else {
                self.record(error: error)
                self.abandonTerminalReplacementSave(recordName: record.recordID.recordName, error: error)
            }
        }
    }

    private func recreateZoneAndRequeue(_ record: CKRecord, syncEngine: CKSyncEngine?) {
        if self.desiredRecords[record.recordID] == nil {
            self.desiredRecords[record.recordID] = record
        }
        syncEngine?.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
        syncEngine?.state.add(pendingRecordZoneChanges: [.saveRecord(record.recordID)])
    }

    private func scheduleRetry(recordID: CKRecord.ID, after delay: TimeInterval, deleting: Bool = false) {
        let originatingEngine = self.engine.map(ObjectIdentifier.init)
        Task { [weak self] in
            do {
                if delay > 0 {
                    try await Task.sleep(for: .seconds(delay))
                }
                await Task.yield()
                guard let self, self.enabled else { return }
                if deleting, !self.persistenceEnvelope.pendingSnapshotDeletes.contains(recordID.recordName) {
                    return
                }
                guard let engine = self.engine,
                      CloudSyncLifecycle.isCurrentEngine(
                          originatingEngine: originatingEngine,
                          currentEngine: ObjectIdentifier(engine))
                else { return }
                engine.state.add(pendingRecordZoneChanges: [
                    deleting ? .deleteRecord(recordID) : .saveRecord(recordID),
                ])
                try await engine.sendChanges(.init(scope: .recordIDs([recordID])))
            } catch is CancellationError {
                return
            } catch {
                self?.record(error: error)
            }
        }
    }

    private func discardPendingSave(_ id: CKRecord.ID, syncEngine: CKSyncEngine) {
        syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(id)])
        self.desiredRecords.removeValue(forKey: id)
        self.pendingSaveHashes.removeValue(forKey: id.recordName)
    }

    private func resolveConflict(with server: CKRecord, syncEngine: CKSyncEngine) async {
        guard self.schemaVersion(server) <= CodexBarSyncSchema.currentVersion else {
            self.discardPendingSave(server.recordID, syncEngine: syncEngine)
            self.cacheSystemFields(server)
            self.persistEnvelope()
            self.state.status.needsAppUpdate = true
            return
        }
        guard let local = self.desiredRecords[server.recordID] else { return }
        self.cacheSystemFields(server)
        if self.localWinsConflict(local, server: server) {
            self.desiredRecords[server.recordID] = Self.copyUserFields(from: local, onto: server)
            self.scheduleRetry(recordID: server.recordID, after: 0)
        } else {
            self.discardPendingSave(server.recordID, syncEngine: syncEngine)
            await self.applyFetchedRecords([server])
        }
    }

    private func localWinsConflict(_ local: CKRecord, server: CKRecord) -> Bool {
        let localValue = SyncConflictValue(
            value: local,
            editCount: self.editCount(local),
            modifiedAt: self.modifiedAt(local))
        let serverValue = SyncConflictValue(
            value: server, editCount: self.editCount(server), modifiedAt: self.modifiedAt(server))
        return SyncConflictResolver.winner(local: localValue, server: serverValue).value === local
    }

    private func scheduleFetchChanges(scopedToSyncZone: Bool) {
        Task { [weak self] in
            await Task.yield()
            await self?.fetchChanges(scopedToSyncZone: scopedToSyncZone)
        }
    }

    private func startPeriodicFetchTimer() {
        self.periodicFetchTask?.cancel()
        self.periodicFetchTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(15 * 60))
                } catch {
                    return
                }
                await self?.fetchChanges()
            }
        }
    }

    private func stopEngine(clearPersistence: Bool) async {
        self.applyGeneration &+= 1
        let retiringEngine = self.engine
        self.engine = nil
        self.configPushTask?.cancel()
        self.snapshotPushTask?.cancel()
        self.periodicFetchTask?.cancel()
        self.desiredRecords = [:]
        self.quotaRetryState.reset()
        self.pendingSaveHashes = [:]
        self.pendingSnapshots = []
        self.hasReconciledLiveSnapshots = false
        if clearPersistence {
            self.persistenceEnvelope = .init(stateSerialization: nil, encodedSystemFields: [:])
            self.lastSnapshotHashes = [:]
            self.skippedTerminalReplacementHashes = [:]
            self.didRehydrateFleetState = false
            try? self.persistence.delete()
            self.state.fleetDevices = [:]
            self.state.fleetSnapshots = [:]
        }
        await retiringEngine?.cancelOperations()
    }

    private func rehydrateFleetStateIfNeeded() {
        guard !self.didRehydrateFleetState else { return }
        self.didRehydrateFleetState = true
        self.state.fleetDevices = self.persistenceEnvelope.fleetDevices
        self.state.fleetSnapshots = self.persistenceEnvelope.fleetSnapshots
    }

    private func record(type: SyncRecordType, id: CKRecord.ID) -> CKRecord {
        if let data = self.persistenceEnvelope.encodedSystemFields[id.recordName],
           let record = CloudSyncPersistence.decodeRecord(from: data),
           record.recordType == type.rawValue
        {
            if let metadata = self.persistenceEnvelope.recordMetadata[id.recordName] {
                if let schemaVersion = metadata.schemaVersion {
                    record["schemaVersion"] = schemaVersion as CKRecordValue
                }
                if let editCount = metadata.editCount {
                    record["editCount"] = editCount as CKRecordValue
                }
                if let modifiedAt = metadata.modifiedAt {
                    record["modifiedAt"] = modifiedAt as CKRecordValue
                }
            }
            return record
        }
        return CKRecord(recordType: type.rawValue, recordID: id)
    }

    private func recordID(named recordName: String) -> CKRecord.ID {
        CKRecord.ID(recordName: recordName, zoneID: Self.zoneID)
    }

    private func cacheSystemFields(_ record: CKRecord, uploadedSecretFields: Set<String>? = nil) {
        CloudSyncPersistence.cacheSystemFields(
            of: record,
            uploadedSecretFields: uploadedSecretFields,
            in: &self.persistenceEnvelope)
    }

    private func persistEnvelope() {
        do {
            try self.persistence.save(self.persistenceEnvelope)
            self.envelopeNeedsSave = false
        } catch {
            self.logger.error("Failed to persist CloudKit sync state: \(error)")
        }
    }

    private func encryptedStringFields(_ record: CKRecord) -> [String: String] {
        Dictionary(uniqueKeysWithValues: record.encryptedValues.allKeys().compactMap { key in
            (record.encryptedValues[key] as? String).map { (key, $0) }
        })
    }

    nonisolated static func copyUserFields(from source: CKRecord, onto server: CKRecord) -> CKRecord {
        // allKeys() includes encrypted field names, but CloudKit throws NSInvalidArgumentException
        // when an encrypted field goes through the plain subscript — every key must stay on the
        // API surface (plain vs encryptedValues) it was written with.
        let serverEncryptedKeys = Set(server.encryptedValues.allKeys())
        let sourceEncryptedKeys = Set(source.encryptedValues.allKeys())
        for key in server.allKeys() where !serverEncryptedKeys.contains(key) {
            server[key] = nil
        }
        for key in serverEncryptedKeys {
            server.encryptedValues[key] = nil
        }
        for key in source.allKeys() where !sourceEncryptedKeys.contains(key) {
            server[key] = source[key]
        }
        for key in sourceEncryptedKeys {
            server.encryptedValues[key] = source.encryptedValues[key]
        }
        return server
    }

    private func editCount(_ record: CKRecord) -> Int64 {
        (record["editCount"] as? NSNumber)?.int64Value ?? 0
    }

    private func modifiedAt(_ record: CKRecord) -> Date {
        record["modifiedAt"] as? Date ?? .distantPast
    }

    private func schemaVersion(_ record: CKRecord) -> Int {
        (record["schemaVersion"] as? NSNumber)?.intValue ?? 0
    }

    private func record(error: Error) {
        self.logger.error("iCloud sync failed: \(error)")
        self.state.status.lastError = error.localizedDescription
    }

    private static func deviceModel() -> String {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return "unknown" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else { return "unknown" }
        let bytes = buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:))
        return String(bytes: bytes, encoding: .utf8) ?? "unknown"
    }
}

extension CloudSyncEngine {
    func removeDevice(_ deviceID: String) async {
        guard self.enabled, let engine = self.engine else { return }
        do {
            try await engine.fetchChanges(.init(scope: .zoneIDs([Self.zoneID])))
            await self.delegateEventQueue.drain()
            let names = self.state.status.needsAppUpdate ? [] : self.state.recordNames(
                removing: deviceID, currentDeviceID: self.settings.iCloudSyncDeviceID)
            guard self.engine === engine, !names.isEmpty else { return }
            let result = try await engine.database.modifyRecords(
                saving: [], deleting: names.map { self.recordID(named: $0) }, atomically: true)
            for deletion in result.deleteResults.values {
                try deletion.get()
            }
            guard self.engine === engine else { return }
            try await engine.fetchChanges(.init(scope: .zoneIDs([Self.zoneID])))
            await self.delegateEventQueue.drain()
        } catch {
            guard self.engine === engine else { return }
            self.record(error: error)
        }
    }

    func applyDeletedRecords(_ names: [String]) {
        for name in names {
            self.persistenceEnvelope.encodedSystemFields.removeValue(forKey: name)
            self.persistenceEnvelope.recordMetadata.removeValue(forKey: name)
            self.persistenceEnvelope.fleetDevices.removeValue(forKey: name)
            self.persistenceEnvelope.fleetSnapshots.removeValue(forKey: name)
        }
        self.state.removeRecords(names)
        self.persistEnvelope()
    }

    private func finishConfirmedSnapshotMigrations(
        savedRecordNames: [String],
        syncEngine: CKSyncEngine)
    {
        guard !savedRecordNames.isEmpty else { return }
        let toDrop = CloudSyncSnapshotMigration.takeDeletes(
            forSavedRecordNames: savedRecordNames,
            pending: &self.persistenceEnvelope.pendingPredecessorDeletes,
            afterLiveSnapshotReconciliation: self.hasReconciledLiveSnapshots)
        CloudSyncSnapshotMigration.applyConfirmedSaveHashes(
            savedRecordNames: savedRecordNames,
            pendingSaveHashes: &self.pendingSaveHashes,
            lastSnapshotHashes: &self.lastSnapshotHashes)
        self.pendingSnapshots = CloudSyncSnapshotMigration.mergingPendingSnapshots(
            self.pendingSnapshots,
            with: CloudSyncSnapshotMigration.unpublishedFleetSnapshots(
                savedRecordNames: savedRecordNames,
                fleetSnapshots: self.persistenceEnvelope.fleetSnapshots,
                lastSnapshotHashes: self.lastSnapshotHashes))
        guard !toDrop.isEmpty else { return }
        let recordIDs = CloudSyncSnapshotMigration.drop(
            toDrop,
            hashes: &self.lastSnapshotHashes,
            envelope: &self.persistenceEnvelope,
            desiredRecords: &self.desiredRecords,
            zoneID: Self.zoneID)
        for recordID in recordIDs {
            syncEngine.state.add(pendingRecordZoneChanges: [.deleteRecord(recordID)])
        }
        self.rememberPendingSnapshotDeletes(toDrop)
        toDrop.forEach { self.state.fleetSnapshots.removeValue(forKey: $0) }
    }

    private var liveSnapshotRecordNames: Set<String> {
        CloudSyncSnapshotMigration.liveSnapshotRecordNames(
            pendingRecordNames: self.pendingSnapshots.map(\.recordName) +
                self.desiredRecords.keys.map(\.recordName),
            storedRecordNames: self.lastSnapshotHashes.keys)
    }

    private func handleSentRecordDeletes(deletedIDs: [CKRecord.ID], failures: [CKRecord.ID: CKError]) {
        guard !deletedIDs.isEmpty || !failures.isEmpty else { return }
        var finished = Set(deletedIDs.map(\.recordName))
        finished.formUnion(CloudSyncSnapshotMigration.finishedFailedDeleteNames(failures))
        self.forgetPendingSnapshotDeletes(finished)
        for error in CloudSyncSnapshotMigration.reportableFailedDeletes(failures) {
            self.record(error: error)
        }
        guard !failures.isEmpty else { return }
        let retryable = CloudSyncSnapshotMigration.retryableFailedDeletes(
            failures, liveNames: self.liveSnapshotRecordNames)
        for recordID in retryable {
            self.rememberPendingSnapshotDeletes([recordID.recordName])
            let delay = failures[recordID].flatMap(CloudSyncSnapshotMigration.retryDelay(for:)) ?? 1
            self.scheduleRetry(recordID: recordID, after: delay, deleting: true)
        }
    }

    private func rememberPendingSnapshotDeletes(_ names: Set<String>) {
        self.persistenceEnvelope.pendingSnapshotDeletes.formUnion(names)
        self.persistEnvelope()
    }

    private func forgetPendingSnapshotDeletes(_ names: Set<String>) {
        let remaining = self.persistenceEnvelope.pendingSnapshotDeletes.subtracting(names)
        guard remaining != self.persistenceEnvelope.pendingSnapshotDeletes else { return }
        self.persistenceEnvelope.pendingSnapshotDeletes = remaining
        self.persistEnvelope()
    }

    private func cancelPendingSnapshotDeletes(_ names: Set<String>) {
        guard !names.isEmpty else { return }
        self.forgetPendingSnapshotDeletes(names)
        guard let engine = self.engine else { return }
        engine.state.remove(pendingRecordZoneChanges: names.map { name in
            .deleteRecord(self.recordID(named: name))
        })
    }

    private func requeuePendingSnapshotDeletes() {
        let pending = self.persistenceEnvelope.pendingSnapshotDeletes
        guard !pending.isEmpty, let engine = self.engine else { return }
        let names = CloudSyncSnapshotMigration.pendingDeletesToRequeue(
            pendingDeletes: pending, liveNames: self.liveSnapshotRecordNames)
        for name in names {
            engine.state.add(pendingRecordZoneChanges: [.deleteRecord(self.recordID(named: name))])
        }
    }

    private func abandonTerminalReplacementSave(recordName name: String, error: CKError) {
        let abandoned = CloudSyncSnapshotMigration.abandonedReplacementNames(
            failures: [name: error],
            pendingReplacements: Set(self.persistenceEnvelope.pendingPredecessorDeletes.keys))
        if abandoned.contains(name) {
            self.persistenceEnvelope.pendingPredecessorDeletes.removeValue(forKey: name)
        }
        CloudSyncSnapshotMigration.applyTerminalSaveSkip(
            recordName: name,
            error: error,
            pendingSaveHashes: &self.pendingSaveHashes,
            skippedTerminalReplacementHashes: &self.skippedTerminalReplacementHashes)
    }

    private func pushPendingSnapshots() {
        guard let engine = self.engine,
              !self.pendingSnapshots.isEmpty || !self.persistenceEnvelope.pendingSnapshotDeletes.isEmpty,
              !self.state.status.needsAppUpdate else { return }
        do {
            let obsoleteNames = CloudSyncSnapshotMigration.obsoleteRecordNames(
                liveSnapshots: self.pendingSnapshots,
                hashes: self.lastSnapshotHashes,
                envelope: self.persistenceEnvelope)
            if !self.pendingSnapshots.isEmpty {
                CloudSyncSnapshotMigration.retainingObsoletePredecessors(
                    in: &self.persistenceEnvelope.pendingPredecessorDeletes,
                    obsoleteNames: obsoleteNames)
                self.cancelPendingSnapshotDeletes(
                    CloudSyncSnapshotMigration.cancelledPersistedDeletes(
                        pendingDeletes: self.persistenceEnvelope.pendingSnapshotDeletes,
                        liveNames: Set(self.pendingSnapshots.map(\.recordName))))
                self.hasReconciledLiveSnapshots = true
            }
            self.requeuePendingSnapshotDeletes()
            var stillPending: [AccountSnapshotSyncPayload] = []
            for payload in self.pendingSnapshots {
                let hash = try CanonicalSyncJSON.hash(payload)
                if self.skippedTerminalReplacementHashes[payload.recordName] == hash {
                    continue
                }
                let predecessors = CloudSyncSnapshotMigration.predecessorNames(
                    for: payload,
                    obsoleteNames: obsoleteNames)
                // Replace, don't union: a later live email-keyed snapshot must not stay queued
                // for delete after the slot-keyed save is confirmed.
                CloudSyncSnapshotMigration.assigningPredecessors(
                    predecessors,
                    to: payload.recordName,
                    pending: &self.persistenceEnvelope.pendingPredecessorDeletes)
                // Hashes are recorded only after CloudKit confirms a save.
                if self.lastSnapshotHashes[payload.recordName] == hash {
                    if !predecessors.isEmpty {
                        self.finishConfirmedSnapshotMigrations(
                            savedRecordNames: [payload.recordName],
                            syncEngine: engine)
                    }
                    continue
                }
                if self.pendingSaveHashes[payload.recordName] != nil {
                    self.persistenceEnvelope.fleetSnapshots[payload.recordName] = payload
                    stillPending.append(payload)
                    continue
                }
                let recordID = self.recordID(named: payload.recordName)
                let record = self.record(type: .accountSnapshot, id: recordID)
                record["schemaVersion"] = payload.schemaVersion as CKRecordValue
                record["provider"] = payload.provider.rawValue as CKRecordValue
                record["deviceID"] = payload.deviceID as CKRecordValue
                record["accountKey"] = payload.accountKey as CKRecordValue
                record["fetchedAt"] = payload.fetchedAt as CKRecordValue
                record.encryptedValues["displayLabel"] = payload.displayLabel as CKRecordValue
                record.encryptedValues["usagePayload"] = try CanonicalSyncJSON.string(payload.usage) as CKRecordValue
                self.desiredRecords[recordID] = record
                self.persistenceEnvelope.fleetSnapshots[payload.recordName] = payload
                self.skippedTerminalReplacementHashes.removeValue(forKey: payload.recordName)
                self.pendingSaveHashes[payload.recordName] = hash
                engine.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])
            }
            self.pendingSnapshots = stillPending
            self.lastSnapshotPushAt = Date()
            self.persistEnvelope()
        } catch {
            self.record(error: error)
        }
    }
}
