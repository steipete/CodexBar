#if os(macOS)
import Darwin
import Foundation

/// The notification carries only a request ID. The image stays in a per-request private directory
/// until the requesting CLI copies it to the user-selected destination.
public struct UsageSnapshotExportRequest: Sendable {
    public static let notification = Notification.Name("com.steipete.codexbar.usageSnapshotExport.v1")

    public let id: UUID
    public let directory: URL
    public var response: URL {
        self.directory.appendingPathComponent("snapshot.png")
    }

    public init(id: UUID = UUID()) {
        self.id = id
        self.directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-snapshot-\(id.uuidString)", isDirectory: true)
    }

    public func prepare() throws {
        try FileManager.default.createDirectory(
            at: self.directory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
    }

    public func isPrivateDirectory() -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: self.directory.path) else {
            return false
        }
        return attributes[.type] as? FileAttributeType == .typeDirectory
            && attributes[.ownerAccountID] as? UInt32 == geteuid()
            && attributes[.posixPermissions] as? Int == 0o700
    }
}
#endif
