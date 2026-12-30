import CloudKit
import CodexBarCore
import Foundation

struct CloudSyncPersistence: Sendable {
    struct RecordMetadata: Codable, Sendable {
        var recordType: String
        var schemaVersion: Int?
        var editCount: Int64?
        var modifiedAt: Date?
        /// Names (never values) of non-empty encrypted secret fields last confirmed on CloudKit.
        var uploadedSecretFields: Set<String>?
    }

    struct Envelope: Codable, Sendable {
        var stateSerialization: CKSyncEngine.State.Serialization?
        var encodedSystemFields: [String: Data]
        var recordMetadata: [String: RecordMetadata] = [:]
        var suppressedEnableIntents: Set<String> = []
        var dirtyProviders: Set<String> = []
        var preferencesDirty = false
        var fleetDevices: [String: DeviceSyncPayload] = [:]
        var fleetSnapshots: [String: AccountSnapshotSyncPayload] = [:]
        var pendingSnapshotDeletes: Set<String> = []
        var pendingPredecessorDeletes: [String: Set<String>] = [:]
    }

    let fileURL: URL

    init(fileURL: URL = Self.defaultFileURL()) {
        self.fileURL = fileURL
    }

    func load() -> Envelope {
        guard let data = try? Data(contentsOf: self.fileURL),
              let envelope = try? JSONDecoder().decode(Envelope.self, from: data)
        else {
            return Envelope(stateSerialization: nil, encodedSystemFields: [:])
        }
        // Rewriting also strips the legacy recordFields payload, which could contain encrypted values.
        try? self.save(envelope)
        return envelope
    }

    func save(_ envelope: Envelope) throws {
        let directory = self.fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(envelope).write(to: self.fileURL, options: [.atomic])
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o600))],
            ofItemAtPath: self.fileURL.path)
    }

    func delete() throws {
        guard FileManager.default.fileExists(atPath: self.fileURL.path) else { return }
        try FileManager.default.removeItem(at: self.fileURL)
    }

    static func encodeSystemFields(of record: CKRecord) -> Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: archiver)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    static func decodeRecord(from data: Data) -> CKRecord? {
        guard let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        unarchiver.requiresSecureCoding = true
        defer { unarchiver.finishDecoding() }
        return CKRecord(coder: unarchiver)
    }

    static func nonEmptyEncryptedSecretFieldNames(in record: CKRecord) -> Set<String>? {
        let names = Set(record.encryptedValues.allKeys().filter { key in
            guard let value = record.encryptedValues[key] as? String else { return false }
            return !value.isEmpty
        })
        return names.isEmpty ? nil : names
    }

    static func cacheSystemFields(
        of record: CKRecord,
        uploadedSecretFields: Set<String>? = nil,
        in envelope: inout Envelope)
    {
        let secretFields: Set<String>? = if let uploadedSecretFields {
            uploadedSecretFields.isEmpty ? nil : uploadedSecretFields
        } else if record.recordType == SyncRecordType.providerIntent.rawValue {
            self.nonEmptyEncryptedSecretFieldNames(in: record)
        } else {
            nil
        }
        envelope.encodedSystemFields[record.recordID.recordName] = self.encodeSystemFields(of: record)
        envelope.recordMetadata[record.recordID.recordName] = RecordMetadata(
            recordType: record.recordType,
            schemaVersion: (record["schemaVersion"] as? NSNumber)?.intValue,
            editCount: (record["editCount"] as? NSNumber)?.int64Value,
            modifiedAt: record["modifiedAt"] as? Date,
            uploadedSecretFields: secretFields)
    }

    static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base
            .appendingPathComponent("com.steipete.codexbar", isDirectory: true)
            .appendingPathComponent("sync", isDirectory: true)
            .appendingPathComponent("engine-state.json")
    }
}

extension CloudSyncPersistence.Envelope {
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.stateSerialization = try container.decodeIfPresent(
            CKSyncEngine.State.Serialization.self,
            forKey: .stateSerialization)
        self.encodedSystemFields = try container.decodeIfPresent(
            [String: Data].self,
            forKey: .encodedSystemFields) ?? [:]
        self.recordMetadata = try container.decodeIfPresent(
            [String: CloudSyncPersistence.RecordMetadata].self,
            forKey: .recordMetadata) ?? [:]
        self.suppressedEnableIntents = try container.decodeIfPresent(
            Set<String>.self,
            forKey: .suppressedEnableIntents) ?? []
        self.dirtyProviders = try container.decodeIfPresent(
            Set<String>.self,
            forKey: .dirtyProviders) ?? []
        self.preferencesDirty = try container.decodeIfPresent(
            Bool.self,
            forKey: .preferencesDirty) ?? false
        self.fleetDevices = try container.decodeIfPresent(
            [String: DeviceSyncPayload].self,
            forKey: .fleetDevices) ?? [:]
        self.fleetSnapshots = try container.decodeIfPresent(
            [String: AccountSnapshotSyncPayload].self,
            forKey: .fleetSnapshots) ?? [:]
        self.pendingSnapshotDeletes = try container.decodeIfPresent(
            Set<String>.self,
            forKey: .pendingSnapshotDeletes) ?? []
        self.pendingPredecessorDeletes = try container.decodeIfPresent(
            [String: Set<String>].self,
            forKey: .pendingPredecessorDeletes) ?? [:]
    }
}
